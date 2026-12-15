import Foundation

public struct ScriptSelection: Hashable, Sendable, Codable {
    public var anchor: Int
    public var head: Int

    public init(anchor: Int, head: Int) {
        self.anchor = anchor
        self.head = head
    }

    public static func caret(_ position: Int) -> ScriptSelection {
        ScriptSelection(anchor: position, head: position)
    }
}

public enum ScriptValue: Hashable, Sendable, Codable {
    case text(String)
    case integer(Int)
    case boolean(Bool)
    case choice(String)
    case position(Int)
    case range(Range<Int>)
}

public enum CaretMove: String, Hashable, Sendable, Codable, CaseIterable {
    case left, right, up, down, lineStart, lineEnd, documentStart, documentEnd
}

public enum ScriptStep: Hashable, Sendable, Codable {
    case type(String)
    case paste(String)
    case commitInput(String)
    case move(CaretMove)
    case select([ScriptSelection])
    case addSelection(ScriptSelection)
    case command(String, [String: ScriptValue])
    case undo
    case redo
    case expectText(String)
    case expectSelections([ScriptSelection])
    case expectUndoSteps(Int)
}

public struct Script: Hashable, Sendable, Codable {
    public var start: String
    public var steps: [ScriptStep]

    public init(start: String = "", _ steps: [ScriptStep]) {
        self.start = start
        self.steps = steps
    }

    /// Encodes the script as deterministic JSON for storage and error reports.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Decodes a script from JSON produced by `encoded()`.
    public init(decoding data: Data) throws {
        self = try JSONDecoder().decode(Script.self, from: data)
    }
}
