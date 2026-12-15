import FugueCommands
import Testing

@MainActor
final class EmptyContext: CommandContext {}

/// A command that does nothing, for tests about names and lists.
@MainActor
func plainCommand(_ name: String, title: String = "Title", translations: [String: String] = [:]) -> Command {
    Command(
        name: name, title: CommandText(title, translations: translations), summary: CommandText("Summary"),
        run: { _, _ in .completed(nil) }
    )
}

@MainActor
@Suite struct RegistryRules {
    private let registry = CommandRegistry()
    private let context = EmptyContext()

    // MARK: Rule 1

    @Test func fugueCommandsR1AppsAndModulesRegisterUnderTheirOwnNames() async throws {
        try registry.register(plainCommand("MDView.openNote"), owner: "MDView")
        try registry.registerBuiltIn(plainCommand("FugueText.deleteLine"), module: "FugueText")
        #expect(registry.allCommands.map(\.name) == ["FugueText.deleteLine", "MDView.openNote"])
        #expect(await registry.run("MDView.openNote", caller: .user, context: context) == .completed(nil))
    }

    @Test func fugueCommandsR1ARetiredNameStillRunsAndPointsToTheNewOne() async throws {
        try registry.register(plainCommand("MDView.openDocument"), owner: "MDView")
        try registry.retire("MDView.openNote", replacedBy: "MDView.openDocument")

        #expect(await registry.run("MDView.openNote", caller: .user, context: context) == .completed(nil))
        let old = try #require(registry.allCommands.first { $0.name == "MDView.openNote" })
        #expect(old.replacedBy == "MDView.openDocument")
        let new = try #require(registry.allCommands.first { $0.name == "MDView.openDocument" })
        #expect(new.replacedBy == nil)
        #expect(registry.index(language: "en", context: context).search("").map(\.name) == ["MDView.openDocument"])
    }

    @Test func fugueCommandsR1ARetiredNameNeedsAReplacementThatExists() {
        #expect(throws: RegistrationError.unknownReplacement("MDView.openDocument")) {
            try registry.retire("MDView.openNote", replacedBy: "MDView.openDocument")
        }
    }

    // MARK: Rule 3

    @Test(arguments: [
        "openNote", "MDView.", ".openNote", "MDView.OpenNote", "MDView.open-note", "MDView.open note",
        "MDView.open.note", "MDView.打開", "",
    ])
    func fugueCommandsR3ABadNameIsRefused(name: String) {
        #expect(throws: RegistrationError.invalidName(name)) {
            try registry.register(plainCommand(name), owner: "MDView")
        }
        #expect(registry.allCommands.isEmpty)
    }

    @Test func fugueCommandsR3ADuplicateIsRefusedAndTheFirstStays() throws {
        try registry.register(plainCommand("MDView.openNote", title: "First"), owner: "MDView")
        #expect(throws: RegistrationError.duplicateName("MDView.openNote")) {
            try registry.register(plainCommand("MDView.openNote", title: "Second"), owner: "MDView")
        }
        #expect(registry.allCommands.map(\.title.english) == ["First"])
    }

    @Test func fugueCommandsR3ACommandCanBeUnregistered() async throws {
        try registry.register(plainCommand("MDView.openNote"), owner: "MDView")
        registry.unregister("MDView.openNote")
        #expect(registry.allCommands.isEmpty)
        #expect(await registry.run("MDView.openNote", caller: .user, context: context) == .unknownCommand)
        try registry.register(plainCommand("MDView.openNote"), owner: "MDView")
        #expect(registry.allCommands.count == 1)
    }

    @Test func fugueCommandsR1R3NobodyRegistersUnderAnotherName() {
        #expect(throws: RegistrationError.wrongOwner("CodeView.openNote")) {
            try registry.register(plainCommand("CodeView.openNote"), owner: "MDView")
        }
        #expect(throws: RegistrationError.reservedOwner("FugueNotes")) {
            try registry.register(plainCommand("FugueNotes.openNote"), owner: "FugueNotes")
        }
        #expect(throws: RegistrationError.reservedOwner("FugueText")) {
            try registry.register(plainCommand("FugueText.deleteLine"), owner: "FugueText")
        }
    }

    // MARK: Rule 2 and rule 12

    @Test func fugueCommandsR2R12TheCompleteListHasEveryField() throws {
        let parameter = CommandParameter(
            name: "path", type: .text, summary: CommandText("Which note"), need: .required
        )
        let title = CommandText("Open Note", translations: ["zh-Hant": "打開筆記"])
        let summary = CommandText("Opens one note", translations: ["zh-Hant": "打開一份筆記"])
        try registry.register(
            Command(
                name: "MDView.openNote", title: title, summary: summary, parameters: [parameter], agentsMayRun: true,
                run: { _, _ in .completed(nil) }
            ),
            owner: "MDView"
        )
        try registry.register(plainCommand("MDView.closeNote"), owner: "MDView")

        #expect(registry.allCommands.map(\.name) == ["MDView.closeNote", "MDView.openNote"])
        #expect(
            registry.allCommands.last
                == CommandListing(
                    name: "MDView.openNote", title: title, summary: summary, parameters: [parameter],
                    agentsMayRun: true, replacedBy: nil
                ))
        #expect(registry.allCommands.first?.agentsMayRun == false, "agents may run nothing unless the command says so")
    }

    // MARK: Rule 11

    @Test func fugueCommandsR11AMissingTranslationShowsEnglish() async throws {
        let translated = CommandText("Undo", translations: ["zh-Hant": "復原"])
        #expect(translated.text(in: "zh-Hant") == "復原")
        #expect(translated.text(in: "ja") == "Undo")
        #expect(translated.text(in: "en") == "Undo")

        try registry.register(
            Command(
                name: "MDView.openNote", title: CommandText("Open Note"), summary: CommandText("Opens one note"),
                unavailableReason: { _ in CommandText("No note is there") }, run: { _, _ in .completed(nil) }
            ),
            owner: "MDView"
        )
        let match = try #require(registry.index(language: "zh-Hant", context: context).search("open").first)
        #expect(match.title == "Open Note")
        #expect(match.unavailableReason == "No note is there")
    }
}
