// Stub declarations matching Contracts/FugueCheck.swift; every member stops with fatalError.

@MainActor
public final class SimpleTextModel: ScriptTarget {
    public init(_ text: String) { fatalError("Unimplemented") }
    public var text: String { fatalError("Unimplemented") }
    public var undoStepCount: Int { fatalError("Unimplemented") }
    public func insert(
        _ text: String, as input: ScriptInput, selections: [ScriptSelection]
    ) async throws -> [ScriptSelection] { fatalError("Unimplemented") }
    public func perform(
        _ command: String, arguments: [String: ScriptValue], selections: [ScriptSelection]
    ) async throws -> [ScriptSelection] { fatalError("Unimplemented") }
    public func undo(selections: [ScriptSelection]) async throws -> [ScriptSelection] { fatalError("Unimplemented") }
    public func redo(selections: [ScriptSelection]) async throws -> [ScriptSelection] { fatalError("Unimplemented") }
}
