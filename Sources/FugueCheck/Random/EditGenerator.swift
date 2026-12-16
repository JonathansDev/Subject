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
    public func clamped(toLength length: Int) -> AbstractEdit {
        let limit = max(0, length)
        switch self {
        case .replace(let ranges, let replacement, let author, let undoneBy):
            let clampedRanges = ranges.map { range -> Range<Int> in
                let lower = min(max(0, range.lowerBound), limit)
                let upper = min(max(lower, range.upperBound), limit)
                return lower..<upper
            }
            return .replace(clampedRanges, with: replacement, author: author, undoneBy: undoneBy)
        case .undo, .redo:
            return self
        }
    }
}

/// Generates deterministic sequences of interleaved edits across users, agents, and tools.
public struct EditGenerator: Sendable {
    private let limits: GeneratorLimits
    private let textGenerator: TextGenerator

    public init(limits: GeneratorLimits = .standard) {
        self.limits = limits
        self.textGenerator = TextGenerator(limits: limits, includesRightToLeft: false)
    }

    /// Positions may lie beyond the text once earlier edits have run; clamp each before using it.
    public func edits(count: Int, textLength: Int, using generator: inout SeededGenerator) -> [AbstractEdit] {
        guard count > 0 else { return [] }
        let maxLength = max(0, limits.largeCharacters)
        let snippetLimit = max(1, min(16, max(1, limits.textCharacters)))
        var estimatedLength = max(0, textLength)
        var result: [AbstractEdit] = []
        result.reserveCapacity(count)

        for _ in 0..<count {
            let roll = Int.random(in: 0..<100, using: &generator)
            let edit: AbstractEdit
            if roll < 10 {
                edit = .undo(pickAuthor(using: &generator))
            } else if roll < 18 {
                edit = .redo(pickAuthor(using: &generator))
            } else {
                let (author, undoneBy) = pickAuthorAndUndoOwner(using: &generator)
                let multiSelection = Int.random(in: 0..<100, using: &generator) < 25
                let selectionCount = multiSelection ? Int.random(in: 2...4, using: &generator) : 1
                let kindRoll = Int.random(in: 0..<3, using: &generator)

                let ranges: [Range<Int>]
                let replacement: String
                if kindRoll == 0 || estimatedLength == 0 {
                    ranges = insertRanges(count: selectionCount, length: estimatedLength, using: &generator)
                    replacement = textGenerator.snippet(maxCharacters: snippetLimit, using: &generator)
                } else if kindRoll == 1 {
                    ranges = nonEmptyRanges(count: selectionCount, length: estimatedLength, using: &generator)
                    replacement = ""
                } else {
                    ranges = nonEmptyRanges(count: selectionCount, length: estimatedLength, using: &generator)
                    replacement = textGenerator.snippet(maxCharacters: snippetLimit, using: &generator)
                }

                let removedCount = ranges.reduce(0) { $0 + $1.count }
                let addedCount = ranges.count * replacement.count
                estimatedLength = min(maxLength, max(0, estimatedLength - removedCount + addedCount))
                edit = .replace(ranges, with: replacement, author: author, undoneBy: undoneBy)
            }
            result.append(edit)
        }
        return result
    }

    private func pickAuthor(using generator: inout SeededGenerator) -> EditAuthor {
        switch Int.random(in: 0..<10, using: &generator) {
        case 0..<6:
            return .user
        case 6..<8:
            return .agent(Self.agentNames[Int.random(in: 0..<Self.agentNames.count, using: &generator)])
        default:
            return .tool(Self.toolNames[Int.random(in: 0..<Self.toolNames.count, using: &generator)])
        }
    }

    private func pickAuthorAndUndoOwner(using generator: inout SeededGenerator) -> (EditAuthor, EditAuthor) {
        switch Int.random(in: 0..<10, using: &generator) {
        case 0..<5:
            return (.user, .user)
        case 5..<8:
            let agent = EditAuthor.agent(Self.agentNames[Int.random(in: 0..<Self.agentNames.count, using: &generator)])
            return (agent, agent)
        default:
            let tool = EditAuthor.tool(Self.toolNames[Int.random(in: 0..<Self.toolNames.count, using: &generator)])
            let undoneBy: EditAuthor = Int.random(in: 0..<4, using: &generator) < 3 ? .user : tool
            return (tool, undoneBy)
        }
    }

    private func insertRanges(count: Int, length: Int, using generator: inout SeededGenerator) -> [Range<Int>] {
        let positions = (0..<count).map { _ in Int.random(in: 0...length, using: &generator) }.sorted()
        return positions.map { $0..<$0 }
    }

    private func nonEmptyRanges(count: Int, length: Int, using generator: inout SeededGenerator) -> [Range<Int>] {
        guard length > 0 else { return [0..<0] }
        if count == 1 {
            let start = Int.random(in: 0..<length, using: &generator)
            let end = Int.random(in: (start + 1)...length, using: &generator)
            return [start..<end]
        }

        let points = (0..<(count * 2)).map { _ in Int.random(in: 0...length, using: &generator) }.sorted()
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity(count)
        for index in 0..<count {
            ranges.append(points[index * 2]..<points[index * 2 + 1])
        }
        if ranges.allSatisfy(\.isEmpty) {
            if let expandable = ranges.lastIndex(where: { $0.lowerBound < length }) {
                let start = ranges[expandable].lowerBound
                ranges[expandable] = start..<(start + 1)
            } else {
                ranges[0] = (length - 1)..<length
            }
        }
        return ranges
    }

    private static let agentNames = ["Claude", "Assistant"]
    private static let toolNames = ["Format", "Lint"]
}
