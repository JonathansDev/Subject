import FugueCheck
import Testing

@Suite struct MeasureRules {
    private func time(result: Double, target: Double, previous: Double? = nil) -> MeasuredResult {
        MeasuredResult(
            rule: "Sample rule 2", what: "add one item", input: "1,000 items",
            unit: .milliseconds, runs: 2_000, result: result, target: target, previous: previous
        )
    }

    // MARK: Rule 6

    @Test func fugueCheckR6AMeasuredResultIsOneLine() {
        #expect(
            time(result: 0.421, target: 1).line == """
                Sample rule 2: add one item, input 1,000 items, 99th percentile 0.42 ms over 2000 runs, \
                target 1.00 ms, passed
                """)
        #expect(time(result: 1.5, target: 1).line.hasSuffix("target 1.00 ms, failed"))

        let memory = MeasuredResult(
            rule: "Sample rule 2", what: "keep 100 copies", input: "5 MB", unit: .bytes, runs: 1,
            result: 12_000_000, target: 15_000_000, previous: nil
        )
        #expect(
            memory.line == """
                Sample rule 2: keep 100 copies, input 5 MB, 12000000 bytes, target 15000000 bytes, passed
                """)
    }

    @Test func fugueCheckR6MeetingTheTargetExactlyPasses() {
        #expect(time(result: 1, target: 1).passed)
        #expect(!time(result: 1.01, target: 1).passed)
        #expect(!time(result: 0.01, target: 0).passed)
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
        #expect(calls == 13)
        #expect(measured.runs == 10)
        #expect(measured.unit == .milliseconds)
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
}
