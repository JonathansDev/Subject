import FugueCommands
import Testing

/// Keeps what a command was given.
@MainActor
private final class RecordingContext: CommandContext {
    var calls: [CommandCall] = []
    var isReady = true
}

@MainActor
@Suite struct ExecutionRules {
    private let registry = CommandRegistry()
    private let context = RecordingContext()

    private func register(
        _ name: String, parameters: [CommandParameter] = [], agentsMayRun: Bool = false,
        outcome: CommandOutcome = .completed(nil)
    ) throws {
        try registry.register(
            Command(
                name: name, title: CommandText(name), summary: CommandText("Summary"),
                parameters: parameters, agentsMayRun: agentsMayRun,
                unavailableReason: { context in
                    (context as? RecordingContext)?.isReady == true ? nil : CommandText("Not ready")
                },
                run: { call, context in
                    (context as? RecordingContext)?.calls.append(call)
                    return outcome
                }
            ),
            owner: "Sample"
        )
    }

    private func parameter(_ name: String, _ type: ParameterType, _ need: ParameterNeed = .required) -> CommandParameter {
        CommandParameter(name: name, type: type, summary: CommandText(name), need: need)
    }

    // MARK: Rule 4

    @Test func fugueCommandsR4EveryParameterTypeArrivesAsGiven() async throws {
        try register(
            "Sample.all",
            parameters: [
                parameter("text", .text), parameter("integer", .integer), parameter("boolean", .boolean),
                parameter("choice", .choice(["lf", "crlf"])), parameter("position", .position), parameter("range", .range),
            ])
        let arguments: [String: ParameterValue] = [
            "text": .text("a"), "integer": .integer(2), "boolean": .boolean(true),
            "choice": .choice("crlf"), "position": .position(3), "range": .range(1..<4),
        ]
        let outcome = await registry.run("Sample.all", arguments: arguments, caller: .user, context: context)
        #expect(outcome == .completed(nil))
        #expect(context.calls.map(\.arguments) == [arguments])
    }

    @Test func fugueCommandsR4AMissingParameterIsNamedAndNothingRuns() async throws {
        try register("Sample.insert", parameters: [parameter("text", .text)])
        let outcome = await registry.run("Sample.insert", caller: .user, context: context)
        #expect(outcome == .badParameter("text"))
        #expect(context.calls.isEmpty)
    }

    @Test(arguments: [
        (ParameterType.text, ParameterValue.integer(1)),
        (.integer, .text("1")),
        (.boolean, .text("true")),
        (.choice(["lf", "crlf"]), .choice("cr")),
        (.choice(["lf", "crlf"]), .text("lf")),
        (.position, .integer(1)),
        (.range, .position(1)),
    ])
    func fugueCommandsR4AWrongTypeIsNamedAndNothingRuns(type: ParameterType, value: ParameterValue) async throws {
        try register("Sample.one", parameters: [parameter("value", type)])
        let outcome = await registry.run("Sample.one", arguments: ["value": value], caller: .user, context: context)
        #expect(outcome == .badParameter("value"))
        #expect(context.calls.isEmpty)
    }

    @Test func fugueCommandsR4AnOptionalParameterGetsItsDefault() async throws {
        try register(
            "Sample.find",
            parameters: [
                parameter("matchesCase", .boolean, .optional(default: .boolean(false)))
            ])
        _ = await registry.run("Sample.find", caller: .user, context: context)
        _ = await registry.run("Sample.find", arguments: ["matchesCase": .boolean(true)], caller: .user, context: context)
        #expect(context.calls.map { $0.arguments["matchesCase"] } == [.boolean(false), .boolean(true)])
    }

    @Test func fugueCommandsR4WhatComesFromTheContextMayBeLeftOut() async throws {
        try register("Sample.insert", parameters: [parameter("range", .range, .fromContext)], agentsMayRun: true)
        #expect(await registry.run("Sample.insert", caller: .user, context: context) == .completed(nil))
        #expect(await registry.run("Sample.insert", caller: .agent("Claude"), context: context) == .completed(nil))
        #expect(context.calls.map { $0.arguments["range"] } == [nil, nil])
    }

    // MARK: Rule 5

    @Test func fugueCommandsR5AllSevenOutcomes() async throws {
        struct Broken: Error {}
        let report = CommandReport(CommandText("Replaced 2"), details: ["replaced": .integer(2)])
        try register("Sample.done", outcome: .completed(report))
        let waiting = CommandReport(CommandText("Waiting for the user"), details: ["suggestion": .integer(7)])
        try register("Sample.waits", outcome: .waiting(waiting))
        try register("Sample.needsText", parameters: [parameter("text", .text)])
        try registry.register(
            Command(
                name: "Sample.breaks", title: CommandText("Breaks"), summary: CommandText("Breaks"),
                run: { _, _ in throw Broken() }
            ),
            owner: "Sample"
        )

        #expect(await registry.run("Sample.done", caller: .user, context: context) == .completed(report))
        #expect(await registry.run("Sample.waits", caller: .user, context: context) == .waiting(waiting))
        #expect(await registry.run("Sample.done", caller: .agent("Claude"), context: context) == .callerNotAllowed)
        #expect(await registry.run("Sample.needsText", caller: .user, context: context) == .badParameter("text"))
        #expect(await registry.run("Sample.nothing", caller: .user, context: context) == .unknownCommand)
        guard case .failed(let reason) = await registry.run("Sample.breaks", caller: .user, context: context) else {
            Issue.record("a thrown error is not reported as failed")
            return
        }
        #expect(!reason.message.english.isEmpty)
        context.isReady = false
        let unavailable = await registry.run("Sample.done", caller: .user, context: context)
        #expect(unavailable == .unavailable(CommandReport(CommandText("Not ready"))))
    }

    @Test func fugueCommandsR5ACommandMayTakeItsTime() async throws {
        try registry.register(
            Command(
                name: "Sample.slow", title: CommandText("Slow"), summary: CommandText("Slow"),
                run: { _, _ in
                    try await Task.sleep(for: .milliseconds(20))
                    return .completed(nil)
                }
            ),
            owner: "Sample"
        )
        try register("Sample.quick")
        async let slow = registry.run("Sample.slow", caller: .user, context: context)
        let quick = await registry.run("Sample.quick", caller: .user, context: context)
        #expect(quick == .completed(nil))
        #expect(await slow == .completed(nil))
    }

    // MARK: Rule 6

    @Test func fugueCommandsR6AgentsRunOnlyWhatIsOpenToThem() async throws {
        try register("Sample.closed")
        try register("Sample.open", agentsMayRun: true)
        let agent = CommandCaller.agent("Claude")
        #expect(await registry.run("Sample.closed", caller: agent, context: context) == .callerNotAllowed)
        #expect(context.calls.isEmpty)
        #expect(await registry.run("Sample.open", caller: agent, context: context) == .completed(nil))
        #expect(context.calls.map(\.caller) == [agent])
    }

    @Test func fugueCommandsR6ACommandMayRefuseOneCaller() async throws {
        try register("Sample.withdraw", agentsMayRun: true, outcome: .callerNotAllowed)
        let outcome = await registry.run("Sample.withdraw", caller: .agent("Claude"), context: context)
        #expect(outcome == .callerNotAllowed)
    }
}
