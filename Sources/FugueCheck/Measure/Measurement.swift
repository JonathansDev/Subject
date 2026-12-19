import Foundation

private let timeMeasurementRoundCount = 4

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
    /// Time: the counted runs in each round. Memory: 1.
    public let runs: Int
    /// Time: each round's 99th percentile, in the order the rounds ran. Memory: empty, as it is measured once.
    public let rounds: [Double]
    /// Time: the median of `rounds`, which alone decides whether the target is met. Memory: the bytes held.
    public let result: Double
    public let target: Double
    /// The last successful run's result, nil when there is none.
    public let previous: Double?
    /// GitHub's attempt number of this CI run: 1 for its first run, 2 and up for a rerun.
    public let attempt: Int

    /// A time measurement in milliseconds, judged by the median of its rounds.
    public init(
        rule: String, what: String, input: String, runs: Int, rounds: [Double],
        target: Double, previous: Double?, attempt: Int = 1
    ) {
        self.rule = rule
        self.what = what
        self.input = input
        self.unit = .milliseconds
        self.runs = runs
        self.rounds = rounds
        self.result = median(rounds)
        self.target = target
        self.previous = previous
        self.attempt = max(1, attempt)
    }

    /// A memory measurement in bytes, made once.
    public init(
        rule: String, what: String, input: String, bytes: Double, target: Double, previous: Double?, attempt: Int = 1
    ) {
        self.rule = rule
        self.what = what
        self.input = input
        self.unit = .bytes
        self.runs = 1
        self.rounds = []
        self.result = bytes
        self.target = target
        self.previous = previous
        self.attempt = max(1, attempt)
    }

    /// `result` at or under the target.
    public var passed: Bool {
        result <= target
    }

    /// Passed, but at least 20% slower than `previous`; false without a previous result.
    public var isSlower: Bool {
        guard passed, let previous, previous > 0 else { return false }
        return result >= previous * 1.2
    }

    /// Time: "<rule>: <what>, input <input>, 99th percentile <result> ms (median of rounds <round>, <round>,
    /// <round>, <round>), <runs> runs per round, target <target> ms, passed".
    /// Memory: "<rule>: <what>, input <input>, <result> bytes, target <target> bytes, passed".
    /// The last word is "failed" when the target is missed. Times have two decimals, bytes none. From a
    /// rerun (`attempt` above 1), ", attempt <attempt>" stands just before the last word.
    public var line: String {
        let outcome = passed ? "passed" : "failed"
        let attemptSuffix = attempt > 1 ? ", attempt \(attempt)" : ""
        switch unit {
        case .milliseconds:
            let formattedResult = Self.formatTwoDecimals(result)
            let formattedRounds = rounds.map(Self.formatTwoDecimals).joined(separator: ", ")
            let formattedTarget = Self.formatTwoDecimals(target)
            return "\(rule): \(what), input \(input), 99th percentile \(formattedResult) ms "
                + "(median of rounds \(formattedRounds)), \(runs) runs per round, "
                + "target \(formattedTarget) ms\(attemptSuffix), \(outcome)"
        case .bytes:
            let formattedResult = Self.formatWhole(result)
            let formattedTarget = Self.formatWhole(target)
            return "\(rule): \(what), input \(input), \(formattedResult) bytes, "
                + "target \(formattedTarget) bytes\(attemptSuffix), \(outcome)"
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

/// The middle value once sorted; for an even count, the mean of the two middle values.
public func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    if sorted.count.isMultiple(of: 2) {
        return (sorted[middle - 1] + sorted[middle]) / 2.0
    }
    return sorted[middle]
}

/// The variable `GITHUB_RUN_ATTEMPT` in `environment`; 1 when it is absent.
public func runAttempt(environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
    guard let raw = environment["GITHUB_RUN_ATTEMPT"], let value = Int(raw), value >= 1 else {
        return 1
    }
    return value
}

/// Runs `body` in 4 rounds of `runs` counted runs each, with `warmUps` uncounted runs before the first
/// round, and takes each round's 99th percentile.
public func measureTime(
    rule: String, what: String, input: String, target: Double,
    runs: Int, warmUps: Int, previous: Double? = nil, attempt: Int = runAttempt(),
    _ body: () throws -> Void
) rethrows -> MeasuredResult {
    let warmUpCount = max(0, warmUps)
    for _ in 0..<warmUpCount {
        try body()
    }

    let measuredRuns = max(0, runs)
    let clock = ContinuousClock()
    var rounds: [Double] = []
    rounds.reserveCapacity(timeMeasurementRoundCount)

    for _ in 0..<timeMeasurementRoundCount {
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

        rounds.append(percentile99(samples))
    }

    return MeasuredResult(
        rule: rule,
        what: what,
        input: input,
        runs: measuredRuns,
        rounds: rounds,
        target: target,
        previous: previous,
        attempt: attempt
    )
}

/// Runs `body` once and measures the memory its result holds on to.
public func measureMemory<Result>(
    rule: String, what: String, input: String, target: Double, previous: Double? = nil,
    attempt: Int = runAttempt(), _ body: () throws -> Result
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
        bytes: Double(delta),
        target: target,
        previous: previous,
        attempt: attempt
    )
}
