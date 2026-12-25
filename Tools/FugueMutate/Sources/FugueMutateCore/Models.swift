import Foundation

public enum MutantKind: String, Codable, Sendable, CaseIterable {
    case comparison
    case logic
    case one
    case skip
    case `return`
    case boolean

    var sortOrder: Int {
        switch self {
        case .return: 0
        case .skip: 1
        case .comparison: 2
        case .logic: 3
        case .one: 4
        case .boolean: 5
        }
    }
}

public enum MutantOutcome: String, Codable, Sendable {
    case caught
    case survived
    case notCompiled
    case notRun
}

public struct PlannedMutant: Codable, Sendable, Equatable {
    public let number: Int
    public let id: String
    public let path: String
    public let line: Int
    public let column: Int
    public let function: String
    public let kind: MutantKind
    public let original: String
    public let statement: String
    public let compiles: Bool?

    public init(
        number: Int,
        id: String,
        path: String,
        line: Int,
        column: Int,
        function: String,
        kind: MutantKind,
        original: String,
        statement: String,
        compiles: Bool? = nil
    ) {
        self.number = number
        self.id = id
        self.path = path
        self.line = line
        self.column = column
        self.function = function
        self.kind = kind
        self.original = original
        self.statement = statement
        self.compiles = compiles
    }

    public func withCompiles(_ value: Bool) -> PlannedMutant {
        PlannedMutant(
            number: number,
            id: id,
            path: path,
            line: line,
            column: column,
            function: function,
            kind: kind,
            original: original,
            statement: statement,
            compiles: value
        )
    }

    public func withNumber(_ newNumber: Int) -> PlannedMutant {
        PlannedMutant(
            number: newNumber,
            id: id,
            path: path,
            line: line,
            column: column,
            function: function,
            kind: kind,
            original: original,
            statement: statement,
            compiles: compiles
        )
    }
}

public struct MutantResult: Codable, Sendable, Equatable {
    public let number: Int
    public let id: String
    public let path: String
    public let line: Int
    public let column: Int
    public let function: String
    public let kind: MutantKind
    public let original: String
    public let statement: String
    public let compiles: Bool?
    public let generation: String
    public let result: MutantOutcome
    public let tests: [String]
    public let caughtBy: String?
    public let timedOut: Bool?
    public let seconds: Double
    public let key: String

    public init(
        mutant: PlannedMutant,
        generation: String,
        result: MutantOutcome,
        tests: [String],
        caughtBy: String? = nil,
        timedOut: Bool? = nil,
        seconds: Double,
        key: String
    ) {
        self.number = mutant.number
        self.id = mutant.id
        self.path = mutant.path
        self.line = mutant.line
        self.column = mutant.column
        self.function = mutant.function
        self.kind = mutant.kind
        self.original = mutant.original
        self.statement = mutant.statement
        self.compiles = mutant.compiles
        self.generation = generation
        self.result = result
        self.tests = tests
        self.caughtBy = caughtBy
        self.timedOut = timedOut == true ? true : nil
        self.seconds = seconds
        self.key = key
    }
}

public struct TraceEntry: Codable, Sendable, Equatable {
    public let test: String
    public let passed: Bool
    public let knownIssue: Bool
    public let usable: Bool
    public let seconds: Double
    public let lines: [String: [Int]]

    public init(
        test: String,
        passed: Bool,
        knownIssue: Bool,
        usable: Bool,
        seconds: Double,
        lines: [String: [Int]]
    ) {
        self.test = test
        self.passed = passed
        self.knownIssue = knownIssue
        self.usable = usable
        self.seconds = seconds
        self.lines = lines
    }
}

public enum RewriteAction: Sendable, Equatable {
    case earlyReturn(insertOffset: Int, returnExpression: String?)
    case skipStatement(startOffset: Int, endOffset: Int)
    case booleanLiteral(startOffset: Int, endOffset: Int, flippedValue: Bool)
    case binaryOperator(
        startOffset: Int,
        endOffset: Int,
        lhsStart: Int,
        lhsEnd: Int,
        opStart: Int,
        opEnd: Int,
        rhsStart: Int,
        rhsEnd: Int,
        mutatedOperator: String
    )
    case dropOne(
        startOffset: Int,
        endOffset: Int,
        lhsStart: Int,
        lhsEnd: Int
    )

    public var spanStart: Int {
        switch self {
        case .earlyReturn(let offset, _): offset
        case .skipStatement(let start, _): start
        case .booleanLiteral(let start, _, _): start
        case .binaryOperator(let start, _, _, _, _, _, _, _, _): start
        case .dropOne(let start, _, _, _): start
        }
    }

    public var spanEnd: Int {
        switch self {
        case .earlyReturn(let offset, _): offset
        case .skipStatement(_, let end): end
        case .booleanLiteral(_, let end, _): end
        case .binaryOperator(_, let end, _, _, _, _, _, _, _): end
        case .dropOne(_, let end, _, _): end
        }
    }
}

public struct MutantSite: Sendable, Equatable {
    public let mutant: PlannedMutant
    public let action: RewriteAction
    public let startLine: Int
    public let endLine: Int

    public init(mutant: PlannedMutant, action: RewriteAction, startLine: Int, endLine: Int) {
        self.mutant = mutant
        self.action = action
        self.startLine = startLine
        self.endLine = endLine
    }
}

/// Public-safe error: `publicMessage` contains only fixed English sentences and numbers,
/// never file paths, symbol names, source lines, or compiler output.
public struct MutateToolError: Error, Sendable {
    public let publicMessage: String
    public let detailMessage: String

    public init(publicMessage: String, detailMessage: String? = nil) {
        self.publicMessage = publicMessage
        self.detailMessage = detailMessage ?? publicMessage
    }
}

public enum JSONLines {
    public static func encode<T: Encodable>(_ items: [T]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var output = ""
        for item in items {
            let data = try encoder.encode(item)
            output += String(decoding: data, as: UTF8.self)
            output += "\n"
        }
        return output
    }

    public static func encodeLine<T: Encodable>(_ item: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(item)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    public static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> [T] {
        let decoder = JSONDecoder()
        var items: [T] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let item = try decoder.decode(type, from: Data(trimmed.utf8))
            items.append(item)
        }
        return items
    }
}
