public enum ScriptInput: Hashable, Sendable {
    case typing, paste, confirmedInput
}

/// The module under test. The script holds the selections, so every call brings them and takes the
/// moved ones back.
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

/// A step whose expectation was not met. `step` counts from 0.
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

/// Runs from one caret at position 0. Throws `ScriptMismatch` at the first expectation not met.
@MainActor
public func run<Target: ScriptTarget>(
    _ script: Script, makeTarget: @MainActor (String) -> Target
) async throws -> ScriptOutcome { fatalError("Unimplemented") }
