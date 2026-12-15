// Stub declarations matching Contracts/FugueCheck.swift; every executable body stops with fatalError.

public enum EditAuthor: Hashable, Sendable, Codable {
    case user
    case agent(String)
    case tool(String)
}

public enum AbstractEdit: Hashable, Sendable, Codable {
    case replace([Range<Int>], with: String, author: EditAuthor, undoneBy: EditAuthor)
    case undo(EditAuthor)
    case redo(EditAuthor)

    public func clamped(toLength length: Int) -> AbstractEdit { fatalError("Unimplemented") }
}

public struct EditGenerator: Sendable {
    public init(limits: GeneratorLimits = .standard) { fatalError("Unimplemented") }
    public func edits(count: Int, textLength: Int, using generator: inout SeededGenerator) -> [AbstractEdit] {
        fatalError("Unimplemented")
    }
}
