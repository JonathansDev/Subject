// Stub declarations matching Contracts/FugueCheck.swift; every computed property and function stops with fatalError.

public enum MeasureUnit: String, Hashable, Sendable {
    case milliseconds = "ms"
    case bytes = "bytes"
}

public struct MeasuredResult: Hashable, Sendable {
    public let rule: String
    public let what: String
    public let input: String
    public let unit: MeasureUnit
    public let runs: Int
    public let result: Double
    public let target: Double
    public let previous: Double?

    public init(
        rule: String, what: String, input: String, unit: MeasureUnit, runs: Int,
        result: Double, target: Double, previous: Double?
    ) {
        self.rule = rule
        self.what = what
        self.input = input
        self.unit = unit
        self.runs = runs
        self.result = result
        self.target = target
        self.previous = previous
    }

    public var passed: Bool { fatalError("Unimplemented") }
    public var isSlower: Bool { fatalError("Unimplemented") }
    public var line: String { fatalError("Unimplemented") }
    public var warning: String? { fatalError("Unimplemented") }
}

public func percentile99(_ values: [Double]) -> Double { fatalError("Unimplemented") }

public func measureTime(
    rule: String, what: String, input: String, target: Double,
    runs: Int, warmUps: Int, previous: Double? = nil,
    _ body: () throws -> Void
) rethrows -> MeasuredResult { fatalError("Unimplemented") }

public func measureMemory<Result>(
    rule: String, what: String, input: String, target: Double, previous: Double? = nil,
    _ body: () throws -> Result
) rethrows -> MeasuredResult { fatalError("Unimplemented") }
