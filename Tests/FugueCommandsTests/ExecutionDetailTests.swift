import Foundation
import FugueCommands
import Testing

@MainActor
private final class ExecutionDetailContext: CommandContext {
    var calls: [CommandCall] = []
    var unavailableMessage: CommandText?
}

private struct CustomLocalizedFailure: LocalizedError {
    var errorDescription: String? { "Disk image could not be read" }
}

private struct UndescribedFailure: Error {}

private struct BlankLocalizedFailure: LocalizedError {
    var errorDescription: String? { "   \n  " }
}

@MainActor
@Suite struct ExecutionDetailTests {
    private let registry = CommandRegistry()
    private let context = ExecutionDetailContext()

    private func registerSample(
        _ name: String,
        parameters: [CommandParameter] = [],
        agentsMayRun: Bool = false,
        outcome: CommandOutcome = .completed(nil)
    ) throws {
        try registry.register(
            Command(
                name: name,
                title: CommandText(name),
                summary: CommandText("Summary"),
                parameters: parameters,
                agentsMayRun: agentsMayRun,
                unavailableReason: { context in
                    (context as? ExecutionDetailContext)?.unavailableMessage
                },
                run: { call, context in
                    (context as? ExecutionDetailContext)?.calls.append(call)
                    return outcome
                }
            ),
            owner: "Sample"
        )
    }

    private func param(_ name: String, _ type: ParameterType, _ need: ParameterNeed) -> CommandParameter {
        CommandParameter(name: name, type: type, summary: CommandText(name), need: need)
    }

    @Test func optionalParametersSupplyDefaultsForAllSixTypesAndAllowOverrides() async throws {
        try registerSample(
            "Sample.defaults",
            parameters: [
                param("text", .text, .optional(default: .text("hello"))),
                param("count", .integer, .optional(default: .integer(4))),
                param("wrap", .boolean, .optional(default: .boolean(true))),
                param("ending", .choice(["lf", "crlf", "cr"]), .optional(default: .choice("lf"))),
                param("at", .position, .optional(default: .position(0))),
                param("span", .range, .optional(default: .range(0..<2))),
            ]
        )

        let first = await registry.run("Sample.defaults", caller: .user, context: context)
        #expect(first == .completed(nil))
        #expect(
            context.calls.last?.arguments == [
                "text": .text("hello"),
                "count": .integer(4),
                "wrap": .boolean(true),
                "ending": .choice("lf"),
                "at": .position(0),
                "span": .range(0..<2),
            ]
        )

        let overrides: [String: ParameterValue] = [
            "text": .text("world"),
            "count": .integer(-3),
            "wrap": .boolean(false),
            "ending": .choice("cr"),
            "at": .position(9),
            "span": .range(3..<8),
        ]
        let second = await registry.run("Sample.defaults", arguments: overrides, caller: .user, context: context)
        #expect(second == .completed(nil))
        #expect(context.calls.last?.arguments == overrides)
    }

    @Test func optionalAndContextParametersStillRejectWrongTypes() async throws {
        try registerSample(
            "Sample.typed",
            parameters: [
                param("limit", .integer, .optional(default: .integer(10))),
                param("span", .range, .fromContext),
            ],
            agentsMayRun: true
        )

        let wrongOptional = await registry.run(
            "Sample.typed", arguments: ["limit": .boolean(true)], caller: .user, context: context
        )
        #expect(wrongOptional == .badParameter("limit"))

        let wrongContext = await registry.run(
            "Sample.typed", arguments: ["span": .position(2)], caller: .agent("Claude"), context: context
        )
        #expect(wrongContext == .badParameter("span"))
        #expect(context.calls.isEmpty)
    }

    @Test func fromContextParametersHandleUserAndAgentCorrectly() async throws {
        try registerSample(
            "Sample.replace",
            parameters: [
                param("scope", .range, .fromContext),
                param("target", .range, .fromContext),
            ],
            agentsMayRun: true
        )

        let userOmittedBoth = await registry.run("Sample.replace", caller: .user, context: context)
        #expect(userOmittedBoth == .completed(nil))
        #expect(context.calls.last?.arguments["scope"] == nil)
        #expect(context.calls.last?.arguments["target"] == nil)

        let agentOmittedBoth = await registry.run("Sample.replace", caller: .agent("Claude"), context: context)
        #expect(agentOmittedBoth == .completed(nil))
        #expect(context.calls.last?.caller == .agent("Claude"))
        #expect(context.calls.last?.arguments["scope"] == nil)
        #expect(context.calls.last?.arguments["target"] == nil)

        let agentWithTarget = await registry.run(
            "Sample.replace", arguments: ["target": .range(2..<5)], caller: .agent("Claude"), context: context
        )
        #expect(agentWithTarget == .completed(nil))
        #expect(context.calls.last?.caller == .agent("Claude"))
        #expect(context.calls.last?.arguments["scope"] == nil)
        #expect(context.calls.last?.arguments["target"] == .range(2..<5))
    }

    @Test func boundaryParameterValuesAndChoiceCaseSensitivity() async throws {
        try registerSample(
            "Sample.bounds",
            parameters: [
                param("text", .text, .required),
                param("number", .integer, .required),
                param("position", .position, .required),
                param("range", .range, .required),
                param("mode", .choice(["lf", "crlf"]), .required),
            ]
        )

        let validArgs: [String: ParameterValue] = [
            "text": .text(""),
            "number": .integer(0),
            "position": .position(0),
            "range": .range(0..<0),
            "mode": .choice("lf"),
        ]
        #expect(await registry.run("Sample.bounds", arguments: validArgs, caller: .user, context: context) == .completed(nil))

        var wrongCase = validArgs
        wrongCase["mode"] = .choice("LF")
        #expect(await registry.run("Sample.bounds", arguments: wrongCase, caller: .user, context: context) == .badParameter("mode"))

        try registerSample("Sample.emptyChoice", parameters: [param("mode", .choice([]), .required)])
        let emptyChoiceOutcome = await registry.run(
            "Sample.emptyChoice", arguments: ["mode": .choice("")], caller: .user, context: context
        )
        #expect(emptyChoiceOutcome == .badParameter("mode"))
    }

    @Test func unavailableCommandSkipsExecutionAndPreservesLocalizedReason() async throws {
        let reason = CommandText("Nothing to undo", translations: ["zh-Hant": "沒有可復原的修改"])
        context.unavailableMessage = reason
        try registerSample("Sample.undo")

        let outcome = await registry.run("Sample.undo", caller: .user, context: context)
        #expect(outcome == .unavailable(CommandReport(reason)))
        #expect(context.calls.isEmpty)
    }

    @Test func thrownErrorAndDirectFailureReturnFailedOutcome() async throws {
        try registry.register(
            Command(
                name: "Sample.throwsLocalized",
                title: CommandText("Throws"),
                summary: CommandText("Throws localized error"),
                run: { _, _ in throw CustomLocalizedFailure() }
            ),
            owner: "Sample"
        )
        try registry.register(
            Command(
                name: "Sample.throwsPlain",
                title: CommandText("Throws Plain"),
                summary: CommandText("Throws undescribed error"),
                run: { _, _ in throw UndescribedFailure() }
            ),
            owner: "Sample"
        )
        try registry.register(
            Command(
                name: "Sample.throwsBlank",
                title: CommandText("Throws Blank"),
                summary: CommandText("Throws blank localized error"),
                run: { _, _ in throw BlankLocalizedFailure() }
            ),
            owner: "Sample"
        )
        let directReport = CommandReport(
            CommandText("Command failed", translations: ["zh-Hant": "指令執行失敗"]),
            details: ["code": .integer(42)]
        )
        try registerSample("Sample.directFail", outcome: .failed(directReport))

        let thrownOutcome = await registry.run("Sample.throwsLocalized", caller: .user, context: context)
        guard case .failed(let report) = thrownOutcome else {
            Issue.record("Expected thrown error to become .failed")
            return
        }
        #expect(report.message == CommandText("Disk image could not be read"))

        let plainOutcome = await registry.run("Sample.throwsPlain", caller: .user, context: context)
        #expect(plainOutcome == .failed(CommandReport(CommandText("Command failed."))))

        let blankOutcome = await registry.run("Sample.throwsBlank", caller: .user, context: context)
        #expect(blankOutcome == .failed(CommandReport(CommandText("Command failed."))))

        let directOutcome = await registry.run("Sample.directFail", caller: .user, context: context)
        #expect(directOutcome == .failed(directReport))
    }

    @Test func onlyUserCompletedRunsEnterRecentCommands() async throws {
        let waitingReport = CommandReport(CommandText("Waiting"), details: ["suggestion": .integer(3)])
        try registerSample("Sample.ok", agentsMayRun: true)
        try registerSample("Sample.needsArg", parameters: [param("text", .text, .required)])
        try registerSample("Sample.waits", agentsMayRun: true, outcome: .waiting(waitingReport))
        try registerSample("Sample.fails", outcome: .failed(CommandReport(CommandText("Boom"))))
        try registerSample("Sample.blocked", outcome: .unavailable(CommandReport(CommandText("Blocked"))))
        try registerSample("Sample.refused", agentsMayRun: true, outcome: .callerNotAllowed)

        _ = await registry.run("Sample.unknown", caller: .user, context: context)
        _ = await registry.run("Sample.needsArg", caller: .user, context: context)
        let agentWaiting = await registry.run("Sample.waits", caller: .agent("Claude"), context: context)
        #expect(agentWaiting == .waiting(waitingReport))
        let userWaiting = await registry.run("Sample.waits", caller: .user, context: context)
        #expect(userWaiting == .waiting(waitingReport))
        _ = await registry.run("Sample.fails", caller: .user, context: context)
        _ = await registry.run("Sample.blocked", caller: .user, context: context)
        _ = await registry.run("Sample.refused", caller: .user, context: context)
        _ = await registry.run("Sample.ok", caller: .agent("Claude"), context: context)
        #expect(registry.exportRecentCommands().isEmpty)

        context.unavailableMessage = CommandText("Not ready")
        _ = await registry.run("Sample.ok", caller: .user, context: context)
        #expect(registry.exportRecentCommands().isEmpty)

        context.unavailableMessage = nil
        let completed = await registry.run("Sample.ok", caller: .user, context: context)
        #expect(completed == .completed(nil))
        #expect(registry.exportRecentCommands() == ["Sample.ok"])
    }

    @Test func concurrentAsyncCommandsPreserveIndependentCallsAndOutcomes() async throws {
        try registry.register(
            Command(
                name: "Sample.echo",
                title: CommandText("Echo"),
                summary: CommandText("Echoes tag after yielding"),
                parameters: [param("tag", .text, .required)],
                agentsMayRun: true,
                run: { call, context in
                    try await Task.sleep(for: .milliseconds(10))
                    (context as? ExecutionDetailContext)?.calls.append(call)
                    guard case .text(let tag) = call.arguments["tag"] else {
                        return .badParameter("tag")
                    }
                    return .completed(CommandReport(CommandText(tag), details: ["tag": .text(tag)]))
                }
            ),
            owner: "Sample"
        )

        async let userOutcome = registry.run(
            "Sample.echo", arguments: ["tag": .text("first")], caller: .user, context: context
        )
        async let agentOutcome = registry.run(
            "Sample.echo", arguments: ["tag": .text("second")], caller: .agent("Codex"), context: context
        )

        let (first, second) = await (userOutcome, agentOutcome)
        #expect(first == .completed(CommandReport(CommandText("first"), details: ["tag": .text("first")])))
        #expect(second == .completed(CommandReport(CommandText("second"), details: ["tag": .text("second")])))
        #expect(context.calls.count == 2)
        #expect(Set(context.calls.map(\.caller)) == [.user, .agent("Codex")])
    }
}
