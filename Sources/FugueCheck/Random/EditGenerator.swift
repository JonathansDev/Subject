public enum EditAuthor: Hashable, Sendable, Codable {
    case user
    case agent(String)
    case tool(String)
}

/// An edit described without any Fugue type. Positions count characters (graphemes).
public enum AbstractEdit: Hashable, Sendable, Codable {
    /// Every range gets the same text. Ranges are in order and do not overlap.
    case replace([Range<Int>], with: String, author: EditAuthor, undoneBy: EditAuthor)
    case undo(EditAuthor)
    case redo(EditAuthor)

    /// The same edit with every position beyond `length` moved to `length`.
    public func clamped(toLength length: Int) -> AbstractEdit { fatalError("Unimplemented") }
}

public struct EditGenerator: Sendable {
    public init(limits: GeneratorLimits = .standard) { fatalError("Unimplemented") }
    /// Positions may lie beyond the text once earlier edits have run; clamp each before using it.
    public func edits(count: Int, textLength: Int, using generator: inout SeededGenerator) -> [AbstractEdit] {
        fatalError("Unimplemented")
    }
}
