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
    public var passed: Bool {
        result <= target
    }

    /// Passed, but at least 20% slower than `previous`; false without a previous result.
    public var isSlower: Bool {
        guard passed, let previous, previous > 0 else { return false }
        return result >= previous * 1.2
    }

    /// Time: "<rule>: <what>, input <input>, 99th percentile <result> ms over <runs> runs, target <target> ms, passed".
    /// Memory: "<rule>: <what>, input <input>, <result> bytes, target <target> bytes, passed".
    /// The last word is "failed" when the target is missed. Time has two decimals, bytes none.
    public var line: String {
        let outcome = passed ? "passed" : "failed"
        switch unit {
        case .milliseconds:
            let formattedResult = Self.formatTwoDecimals(result)
            let formattedTarget = Self.formatTwoDecimals(target)
            return "\(rule): \(what), input \(input), 99th percentile \(formattedResult) ms "
                + "over \(runs) runs, target \(formattedTarget) ms, \(outcome)"
        case .bytes:
            let formattedResult = Self.formatWhole(result)
            let formattedTarget = Self.formatWhole(target)
            return "\(rule): \(what), input \(input), \(formattedResult) bytes, target \(formattedTarget) bytes, \(outcome)"
        }
    }

    /// "Warning: " and the slowdown when `isSlower`, otherwise nil.
    public var warning: String? {
        guard isSlower, let previous, previous > 0 else { return nil }
        let percent = Int(((result - previous) / previous * 100.0).rounded())
        let formattedResult = unit == .milliseconds ? Self.formatTwoDecimals(result) : Self.formatWhole(result)
        let formattedPrevious = unit == .milliseconds ? Self.formatTwoDecimals(previous) : Self.formatWhole(previous)
        return "Warning: \(rule) (\(what)) is \(percent)% slower than previous "
            + "(\(formattedResult) \(unit.rawValue) vs \(formattedPrevious) \(unit.rawValue))"
    }

    private static func formatTwoDecimals(_ value: Double) -> String {
        guard value.isFinite else { return String(value) }
        let sign = value < 0 ? "-" : ""
        let scaled = (abs(value) * 100.0).rounded()
        guard scaled < Double(Int64.max) else { return String(value) }
        let hundredths = Int64(scaled)
        let whole = hundredths / 100
        let fraction = hundredths % 100
        let padded = fraction < 10 ? "0\(fraction)" : "\(fraction)"
        return "\(sign)\(whole).\(padded)"
    }

    private static func formatWhole(_ value: Double) -> String {
        guard value.isFinite else { return String(value) }
        let rounded = value.rounded()
        guard abs(rounded) < Double(Int64.max) else { return String(value) }
        return String(Int64(rounded))
    }
}

/// The smallest value that at least 99% of the values do not exceed.
public func percentile99(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let count = sorted.count
    let rank = (99 * count + 99) / 100
    let index = min(max(rank - 1, 0), count - 1)
    return sorted[index]
}

public func measureTime(
    rule: String, what: String, input: String, target: Double,
    runs: Int, warmUps: Int, previous: Double? = nil,
    _ body: () throws -> Void
) rethrows -> MeasuredResult {
    let warmUpCount = max(0, warmUps)
    for _ in 0..<warmUpCount {
        try body()
    }

    let measuredRuns = max(0, runs)
    let clock = ContinuousClock()
    var samples: [Double] = []
    samples.reserveCapacity(measuredRuns)

    for _ in 0..<measuredRuns {
        let start = clock.now
        try body()
        let elapsed = start.duration(to: clock.now)
        let components = elapsed.components
        let milliseconds = Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
        samples.append(milliseconds)
    }

    return MeasuredResult(
        rule: rule,
        what: what,
        input: input,
        unit: .milliseconds,
        runs: measuredRuns,
        result: percentile99(samples),
        target: target,
        previous: previous
    )
}

/// Runs `body` once and measures the memory its result holds on to.
public func measureMemory<Result>(
    rule: String, what: String, input: String, target: Double, previous: Double? = nil,
    _ body: () throws -> Result
) rethrows -> MeasuredResult {
    let before = MemoryUsage.currentFootprintBytes()
    let value = try body()
    let after = withExtendedLifetime(value) {
        MemoryUsage.currentFootprintBytes()
    }
    let delta = after >= before ? after - before : 0
    return MeasuredResult(
        rule: rule,
        what: what,
        input: input,
        unit: .bytes,
        runs: 1,
        result: Double(delta),
        target: target,
        previous: previous
    )
}
