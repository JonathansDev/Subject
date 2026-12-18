import FugueCheck
import Testing

@Suite struct MeasureRules {
    private func time(
        rounds: [Double], target: Double, previous: Double? = nil, attempt: Int = 1
    ) -> MeasuredResult {
        MeasuredResult(
            rule: "Sample rule 2", what: "add one item", input: "1,000 items", runs: 2_000, rounds: rounds,
            target: target, previous: previous, attempt: attempt
        )
    }

    /// Four rounds that all measured `result`.
    private func time(result: Double, target: Double, previous: Double? = nil) -> MeasuredResult {
        time(rounds: Array(repeating: result, count: 4), target: target, previous: previous)
    }

    private func memory(bytes: Double, target: Double, attempt: Int = 1) -> MeasuredResult {
        MeasuredResult(
            rule: "Sample rule 2", what: "keep 100 copies", input: "5 MB", bytes: bytes, target: target, previous: nil,
            attempt: attempt
        )
    }

    // MARK: Rule 6

    @Test func fugueCheckR6AMeasuredResultIsOneLine() {
        #expect(
            time(rounds: [0.503, 0.421, 0.398, 0.419], target: 1).line == """
                Sample rule 2: add one item, input 1,000 items, 99th percentile 0.42 ms \
                (median of rounds 0.50, 0.42, 0.40, 0.42), 2000 runs per round, target 1.00 ms, passed
                """)
        #expect(time(result: 1.5, target: 1).line.hasSuffix("target 1.00 ms, failed"))
        #expect(
            memory(bytes: 12_000_000, target: 15_000_000).line == """
                Sample rule 2: keep 100 copies, input 5 MB, 12000000 bytes, target 15000000 bytes, passed
                """)
    }

    @Test func fugueCheckR6MeetingTheTargetExactlyPasses() {
        #expect(time(result: 1, target: 1).passed)
        #expect(!time(result: 1.01, target: 1).passed)
        #expect(!time(result: 0.01, target: 0).passed)
    }

    @Test func fugueCheckR6TheMedianOfTheRoundsDecides() {
        let oneFastRound = time(rounds: [0.5, 2, 2, 2], target: 1)
        #expect(oneFastRound.result == 2)
        #expect(!oneFastRound.passed)
        #expect(oneFastRound.line.hasSuffix(", failed"))

        let oneSlowRound = time(rounds: [3, 0.5, 0.5, 0.5], target: 1)
        #expect(oneSlowRound.result == 0.5)
        #expect(oneSlowRound.passed)
    }

    @Test func fugueCheckR6TheMedianIsTheMiddleValue() {
        #expect(median([7]) == 7)
        #expect(median([3, 1, 2]) == 2)
        #expect(median([9, 2, 0.5, 2]) == 2)
        #expect(median([5, 1, 4, 1, 5]) == 4)
    }

    @Test func fugueCheckR6ALineFromARerunSaysWhichAttemptItIs() {
        #expect(
            time(rounds: [0.42, 0.42, 0.42, 0.42], target: 1, attempt: 2).line == """
                Sample rule 2: add one item, input 1,000 items, 99th percentile 0.42 ms \
                (median of rounds 0.42, 0.42, 0.42, 0.42), 2000 runs per round, target 1.00 ms, attempt 2, passed
                """)
        #expect(
            memory(bytes: 12_000_000, target: 15_000_000, attempt: 3).line == """
                Sample rule 2: keep 100 copies, input 5 MB, 12000000 bytes, target 15000000 bytes, attempt 3, passed
                """)
        #expect(!time(result: 0.42, target: 1).line.contains("attempt"))
        #expect(!memory(bytes: 12_000_000, target: 15_000_000).line.contains("attempt"))
    }

    @Test func fugueCheckR6TheAttemptComesFromGitHub() {
        #expect(runAttempt(environment: [:]) == 1)
        #expect(runAttempt(environment: ["GITHUB_RUN_ATTEMPT": "1"]) == 1)
        #expect(runAttempt(environment: ["GITHUB_RUN_ATTEMPT": "3"]) == 3)

        let timed = measureTime(
            rule: "FugueCheck rule 6", what: "nothing", input: "none", target: 1_000, runs: 2, warmUps: 0, attempt: 2
        ) {}
        #expect(timed.attempt == 2)
        let held = measureMemory(rule: "FugueCheck rule 6", what: "nothing", input: "none", target: 1_000, attempt: 3) {
            [UInt8](repeating: 1, count: 10)
        }
        #expect(held.attempt == 3)
    }

    @Test func fugueCheckR6AFifthSlowerThanLastTimeIsAWarning() throws {
        #expect(!time(result: 0.59, target: 1, previous: 0.5).isSlower)
        let slower = time(result: 0.61, target: 1, previous: 0.5)
        #expect(slower.isSlower)
        #expect(slower.passed)
        let warning = try #require(slower.warning)
        #expect(warning.hasPrefix("Warning: "))
        #expect(time(result: 0.61, target: 1, previous: nil).warning == nil)
        #expect(!time(result: 2, target: 1, previous: 0.5).isSlower)
    }

    @Test func fugueCheckR6The99thPercentileLeavesOutTheSlowestHundredth() {
        #expect(percentile99((1...100).map(Double.init)) == 99)
        #expect(percentile99((1...1_000).reversed().map(Double.init)) == 990)
        #expect(percentile99([7]) == 7)
    }

    @Test func fugueCheckR6WarmUpsRunButDoNotCount() {
        var calls = 0
        let measured = measureTime(
            rule: "FugueCheck rule 6", what: "count", input: "none", target: 1_000, runs: 10, warmUps: 3
        ) { calls += 1 }
        // The spec leaves open whether the warm-ups run once or before every round.
        #expect(calls == 4 * 10 + 3 || calls == 4 * (10 + 3))
        #expect(measured.runs == 10)
        #expect(measured.unit == .milliseconds)
    }

    @Test func fugueCheckR6TimeIsMeasuredInFourRounds() {
        let measured = measureTime(
            rule: "FugueCheck rule 6", what: "nothing", input: "none", target: 1_000, runs: 5, warmUps: 1
        ) {}
        #expect(measured.rounds.count == 4)
        #expect(measured.result == median(measured.rounds))
    }

    @Test func fugueCheckR6MemoryIsMeasuredOnce() {
        var calls = 0
        let megabyte = 1_000_000
        let measured = measureMemory(
            rule: "FugueCheck rule 6", what: "hold bytes", input: "20 MB", target: 40_000_000
        ) {
            calls += 1
            return [UInt8](repeating: 1, count: 20 * megabyte)
        }
        #expect(calls == 1)
        #expect(measured.runs == 1)
        #expect(measured.rounds.isEmpty)
        #expect(measured.unit == .bytes)
        #expect(measured.result >= Double(18 * megabyte))
        #expect(measured.passed)
    }

    // MARK: Rule 8

    @Test func fugueCheckR8TheRuleComesFromTheTestName() {
        #expect(ruleLine(testName: "sampleR3RoundTrip") == "Sample rule 3 failed")
        #expect(ruleLine(testName: "sampleR3R4RoundTrip()") == "Sample rules 3, 4 failed")
        #expect(ruleLine(testName: "fugueCommandsR13DeleteLine") == "FugueCommands rule 13 failed")
        #expect(ruleLine(testName: "roundTrip") == nil)
    }

    // MARK: Rule 9

    @Test func fugueCheckR9AKnownIssueDoesNotFailTheTest() {
        struct Flaky: Error {}
        var ran = false
        knownIssue("FG-0", "stands in for a test that fails now and then") {
            ran = true
            throw Flaky()
        }
        #expect(ran)
    }

    @Test func fugueCheckR9AKnownIssueAlsoTakesAFailedExpectation() {
        let words = "known issue".split(separator: " ")
        var ran = false
        knownIssue("FG-0", "stands in for an expectation that fails now and then") {
            ran = true
            #expect(words.count == 3)
        }
        #expect(ran)
    }

    @Test func fugueCheckR9AKnownIssueMayPassThisTime() {
        var ran = false
        knownIssue("FG-0", "stands in for a check that passes this time") {
            ran = true
        }
        #expect(ran)
    }
}
