import FugueCommands
import Testing

@MainActor
private final class RegistryDetailContext: CommandContext {
    var receivedCalls: [CommandCall] = []
    var blockReason: CommandText?
}

@MainActor
private func makeCommand(
    _ name: String,
    title: String = "Title",
    translations: [String: String] = [:],
    parameters: [CommandParameter] = [],
    agentsMayRun: Bool = false
) -> Command {
    Command(
        name: name,
        title: CommandText(title, translations: translations),
        summary: CommandText("Summary for \(title)"),
        parameters: parameters,
        agentsMayRun: agentsMayRun,
        unavailableReason: { context in
            (context as? RegistryDetailContext)?.blockReason
        },
        run: { call, context in
            (context as? RegistryDetailContext)?.receivedCalls.append(call)
            return .completed(CommandReport(CommandText("Ran \(name)")))
        }
    )
}

@MainActor
@Suite struct RegistryDetailTests {
    private let registry = CommandRegistry()
    private let context = RegistryDetailContext()

    @Test(arguments: [
        ("MDView.open_note", "MDView"),
        ("MDView.1open", "MDView"),
        ("MDView.open!", "MDView"),
        ("MDView.open\tnote", "MDView"),
        ("MDView.a.b", "MDView"),
        ("MD!View.openNote", "MD!View"),
        ("MD View.openNote", "MD View"),
        ("筆記.openNote", "筆記"),
        (".", "MDView"),
    ])
    func registerRejectsInvalidActionAndOwnerFormats(name: String, owner: String) {
        #expect(throws: RegistrationError.invalidName(name)) {
            try registry.register(makeCommand(name), owner: owner)
        }
        #expect(registry.allCommands.isEmpty)
    }

    @Test func registerAllowsOwnersContainingFugueNotAsPrefix() throws {
        #expect(throws: RegistrationError.reservedOwner("Fugue")) {
            try registry.register(makeCommand("Fugue.openNote"), owner: "Fugue")
        }
        #expect(throws: RegistrationError.reservedOwner("FugueApp")) {
            try registry.register(makeCommand("FugueApp.openNote"), owner: "FugueApp")
        }

        try registry.register(makeCommand("MyFugue.open2Notes"), owner: "MyFugue")
        try registry.register(makeCommand("App2.a"), owner: "App2")
        #expect(registry.allCommands.map(\.name) == ["App2.a", "MyFugue.open2Notes"])
    }

    @Test func registerBuiltInEnforcesValidationOwnerAndDuplicates() throws {
        #expect(throws: RegistrationError.invalidName("FugueText.BadAction")) {
            try registry.registerBuiltIn(makeCommand("FugueText.BadAction"), module: "FugueText")
        }
        #expect(throws: RegistrationError.wrongOwner("FugueCommands.search")) {
            try registry.registerBuiltIn(makeCommand("FugueCommands.search"), module: "FugueText")
        }

        try registry.registerBuiltIn(makeCommand("Fugue.version", title: "Version"), module: "Fugue")
        try registry.registerBuiltIn(makeCommand("FugueText.deleteLine", title: "Delete Line"), module: "FugueText")
        #expect(throws: RegistrationError.duplicateName("FugueText.deleteLine")) {
            try registry.registerBuiltIn(makeCommand("FugueText.deleteLine", title: "Other"), module: "FugueText")
        }
        #expect(registry.allCommands.map(\.name) == ["Fugue.version", "FugueText.deleteLine"])
    }

    @Test func unregisterUnknownIsNoOpAndReregisterReplacesDefinition() async throws {
        registry.unregister("MDView.doesNotExist")
        try registry.register(makeCommand("MDView.openNote", title: "Old Open"), owner: "MDView")
        try registry.register(makeCommand("MDView.closeNote", title: "Close"), owner: "MDView")

        registry.unregister("MDView.doesNotExist")
        #expect(registry.allCommands.map(\.name) == ["MDView.closeNote", "MDView.openNote"])

        registry.unregister("MDView.openNote")
        #expect(registry.allCommands.map(\.name) == ["MDView.closeNote"])

        try registry.register(makeCommand("MDView.openNote", title: "New Open", agentsMayRun: true), owner: "MDView")
        let listing = try #require(registry.allCommands.first { $0.name == "MDView.openNote" })
        #expect(listing.title.english == "New Open")
        #expect(listing.agentsMayRun)
        let outcome = await registry.run("MDView.openNote", caller: .agent("Claude"), context: context)
        #expect(outcome == .completed(CommandReport(CommandText("Ran MDView.openNote"))))
    }

    @Test func retiredAliasForwardsExecutionParametersAndPermissions() async throws {
        let countParameter = CommandParameter(
            name: "count",
            type: .integer,
            summary: CommandText("How many"),
            need: .optional(default: .integer(1))
        )
        try registry.register(
            makeCommand("MDView.openDocument", title: "Open Document", parameters: [countParameter], agentsMayRun: false),
            owner: "MDView"
        )
        try registry.retire("MDView.openNote", replacedBy: "MDView.openDocument")
        try registry.retire("MDView.loadNote", replacedBy: "MDView.openDocument")

        let forbidden = await registry.run("MDView.openNote", caller: .agent("Claude"), context: context)
        #expect(forbidden == .callerNotAllowed)

        let badType = await registry.run(
            "MDView.openNote", arguments: ["count": .text("two")], caller: .user, context: context
        )
        #expect(badType == .badParameter("count"))

        let firstRun = await registry.run("MDView.openNote", caller: .user, context: context)
        let secondRun = await registry.run(
            "MDView.loadNote", arguments: ["count": .integer(3)], caller: .user, context: context
        )
        #expect(firstRun == .completed(CommandReport(CommandText("Ran MDView.openDocument"))))
        #expect(secondRun == .completed(CommandReport(CommandText("Ran MDView.openDocument"))))
        #expect(context.receivedCalls.map { $0.arguments["count"] } == [.integer(1), .integer(3)])

        context.blockReason = CommandText("No folder open")
        let blocked = await registry.run("MDView.openNote", caller: .user, context: context)
        #expect(blocked == .unavailable(CommandReport(CommandText("No folder open"))))
    }

    @Test func retiredAliasBlocksDuplicateRegistrationAndCanBeUnregistered() async throws {
        try registry.register(makeCommand("MDView.openDocument", title: "Open Document"), owner: "MDView")
        try registry.retire("MDView.openNote", replacedBy: "MDView.openDocument")

        #expect(throws: RegistrationError.duplicateName("MDView.openNote")) {
            try registry.register(makeCommand("MDView.openNote", title: "Conflict"), owner: "MDView")
        }

        registry.unregister("MDView.openNote")
        #expect(await registry.run("MDView.openNote", caller: .user, context: context) == .unknownCommand)
        #expect(registry.allCommands.map(\.name) == ["MDView.openDocument"])
        #expect(
            await registry.run("MDView.openDocument", caller: .user, context: context)
                == .completed(CommandReport(CommandText("Ran MDView.openDocument")))
        )
    }

    @Test func retiredAliasRejectsInvalidNameAndUnregisteredTargetStopsWorking() async throws {
        try registry.register(makeCommand("MDView.openDocument", title: "Open Document"), owner: "MDView")
        #expect(throws: RegistrationError.invalidName("MDView.BadAlias")) {
            try registry.retire("MDView.BadAlias", replacedBy: "MDView.openDocument")
        }

        try registry.retire("MDView.openNote", replacedBy: "MDView.openDocument")
        registry.unregister("MDView.openDocument")
        #expect(await registry.run("MDView.openNote", caller: .user, context: context) == .unknownCommand)
    }

    @Test func commandTextFallsBackToEnglishAndAllCommandsStaysSorted() throws {
        let text = CommandText("Save", translations: ["zh-Hant": "儲存", "ja": "保存"])
        #expect(text.text(in: CommandLanguage("zh-Hant")) == "儲存")
        #expect(text.text(in: CommandLanguage("zh-Hant-TW")) == "儲存")
        #expect(text.text(in: CommandLanguage("zh_Hant_TW")) == "儲存")
        #expect(text.text(in: CommandLanguage("zh-Hans")) == "Save")
        #expect(text.text(in: CommandLanguage("ja")) == "保存")
        #expect(text.text(in: CommandLanguage("fr")) == "Save")
        #expect(text.text(in: CommandLanguage("")) == "Save")
        #expect(text.text(in: .english) == "Save")
        #expect(CommandText("Open") == CommandText("Open", translations: [:]))

        // An empty own translation counts as missing and falls back to the language table, then English.
        let emptyOwn = CommandText("Save", translations: ["zh-Hant": ""])
        #expect(emptyOwn.text(in: CommandLanguage("zh-Hant", table: ["Save": "存檔"])) == "存檔")
        #expect(emptyOwn.text(in: CommandLanguage("zh-Hant", table: ["Save": ""])) == "Save")

        try registry.register(makeCommand("Zed.alpha", title: "Zed Alpha"), owner: "Zed")
        try registry.registerBuiltIn(makeCommand("FugueText.undo", title: "Undo"), module: "FugueText")
        try registry.register(makeCommand("Alpha.omega", title: "Alpha Omega"), owner: "Alpha")
        try registry.retire("Alpha.legacy", replacedBy: "Alpha.omega")

        #expect(
            registry.allCommands.map(\.name) == [
                "Alpha.legacy", "Alpha.omega", "FugueText.undo", "Zed.alpha",
            ]
        )
        let retired = try #require(registry.allCommands.first)
        #expect(retired.replacedBy == "Alpha.omega")
        #expect(retired.title.english == "Alpha Omega")
    }
}
