// Stub declarations matching Contracts/FugueCheck.swift; run(_:makeTarget:) stops with fatalError.

public enum ScriptInput: Hashable, Sendable {
    case typing, paste, confirmedInput
}

@MainActor
public protocol ScriptTarget: AnyObject {
    var text: String { get }
    var undoStepCount: Int { get }
    func insert(_ text: String, as input: ScriptInput, selections: [ScriptSelection]) async throws -> [ScriptSelection]
    func perform(
        _ command: String, arguments: [String: ScriptValue], selections: [ScriptSelection]
    ) async throws -> [ScriptSelection]
    func undo(selections: [ScriptSelection]) async throws -> [ScriptSelection]
    func redo(selections: [ScriptSelection]) async throws -> [ScriptSelection]
}

public struct ScriptOutcome: Hashable, Sendable {
    public var text: String
    public var selections: [ScriptSelection]
    public var undoSteps: Int

    public init(text: String, selections: [ScriptSelection], undoSteps: Int) {
        self.text = text
        self.selections = selections
        self.undoSteps = undoSteps
    }
}

public struct ScriptMismatch: Error, Hashable, Sendable {
    public let step: Int
    public let expected: String
    public let actual: String

    public init(step: Int, expected: String, actual: String) {
        self.step = step
        self.expected = expected
        self.actual = actual
    }
}

@MainActor
public func run<Target: ScriptTarget>(
    _ script: Script, makeTarget: @MainActor (String) -> Target
) async throws -> ScriptOutcome { fatalError("Unimplemented") }
