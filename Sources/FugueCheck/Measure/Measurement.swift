public enum MeasureUnit: String, Hashable, Sendable {
    case milliseconds = "ms"
    case bytes = "bytes"
}

public struct MeasuredResult: Hashable, Sendable {
    /// Spec and rule, such as "FugueText rule 11".
    public let rule: String
    public let what: String
    public let input: String
    public let unit: MeasureUnit
    public let runs: Int
    public let result: Double
    public let target: Double
    /// The last successful run's result, nil when there is none.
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

    /// At or under the target.
    public var passed: Bool { fatalError("Unimplemented") }
    /// Passed, but at least 20% slower than `previous`; false without a previous result.
    public var isSlower: Bool { fatalError("Unimplemented") }
    /// Time: "<rule>: <what>, input <input>, 99th percentile <result> ms over <runs> runs, target <target> ms, passed".
    /// Memory: "<rule>: <what>, input <input>, <result> bytes, target <target> bytes, passed".
    /// The last word is "failed" when the target is missed. Time has two decimals, bytes none.
    public var line: String { fatalError("Unimplemented") }
    /// "Warning: " and the slowdown when `isSlower`, otherwise nil.
    public var warning: String? { fatalError("Unimplemented") }
}

/// The smallest value that at least 99% of the values do not exceed.
public func percentile99(_ values: [Double]) -> Double { fatalError("Unimplemented") }

public func measureTime(
    rule: String, what: String, input: String, target: Double,
    runs: Int, warmUps: Int, previous: Double? = nil,
    _ body: () throws -> Void
) rethrows -> MeasuredResult { fatalError("Unimplemented") }

/// Runs `body` once and measures the memory its result holds on to.
public func measureMemory<Result>(
    rule: String, what: String, input: String, target: Double, previous: Double? = nil,
    _ body: () throws -> Result
) rethrows -> MeasuredResult { fatalError("Unimplemented") }
