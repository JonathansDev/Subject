import Foundation
@testable import FugueCheck
import Testing

/// Internal detail tests for the Random, Measure, and Failure subsystems of FugueCheck.
@Suite struct RandomMeasureTests {
    // MARK: SeededGenerator and seeds

    @Test func seededGeneratorHandlesBoundarySeedsDeterministically() {
        for seed: UInt64 in [0, 1, .max] {
            var first = SeededGenerator(seed: seed)
            var second = SeededGenerator(seed: seed)
            let left = (0..<10).map { _ in first.next() }
            let right = (0..<10).map { _ in second.next() }
            #expect(left == right)
            #expect(Set(left).count == 10)
        }

        var zero = SeededGenerator(seed: 0)
        var maxSeed = SeededGenerator(seed: .max)
        #expect(zero.next() != maxSeed.next())
    }

    @Test func tierSeedsAreUniqueAndOrderedInSize() {
        let push = seeds(for: .push, environment: [:])
        let merge = seeds(for: .merge, environment: [:])
        let step = seeds(for: .step, environment: [:])
        let phase = seeds(for: .phase, environment: [:])
        #expect(Set(push).count == push.count)
        #expect(Set(merge).count == merge.count)
        #expect(Set(step).count == step.count)
        #expect(merge.count > push.count)
        #expect(step.count > merge.count)
        #expect(phase.count > step.count)
    }

    @Test func checkTierEnvironmentParsesFourTiersAndRejectsUnknownValues() throws {
        #expect(try CheckTier.parse(environment: [:]) == .push)
        #expect(try CheckTier.parse(environment: ["FUGUE_TIER": "push"]) == .push)
        #expect(try CheckTier.parse(environment: ["FUGUE_TIER": "merge"]) == .merge)
        #expect(try CheckTier.parse(environment: ["FUGUE_TIER": "step"]) == .step)
        #expect(try CheckTier.parse(environment: ["FUGUE_TIER": "phase"]) == .phase)
        for invalid in ["", "fast", "quick", "complete", "PUSH"] {
            do {
                _ = try CheckTier.parse(environment: ["FUGUE_TIER": invalid])
                Issue.record("expected CheckTier.parse to reject '\(invalid)'")
            } catch {
                let message = error.description
                for name in ["push", "merge", "step", "phase"] {
                    #expect(message.contains(name))
                }
            }
        }
    }

    @Test func parseBaseSeedAndSeedRangeRejectMalformedValues() throws {
        #expect(try parseBaseSeed(environment: [:]) == 0)
        #expect(try parseBaseSeed(environment: ["FUGUE_BASE_SEED": "0"]) == 0)
        #expect(try parseBaseSeed(environment: ["FUGUE_BASE_SEED": "\(UInt64.max)"]) == UInt64.max)

        for badBase in ["", "-1", "+42", " 42", "42 ", "abc", "18446744073709551616"] {
            #expect(throws: SeedEnvironmentError.self) {
                _ = try parseBaseSeed(environment: ["FUGUE_BASE_SEED": badBase])
            }
            #expect(throws: SeedEnvironmentError.self) {
                _ = try parseSeeds(
                    for: .step, environment: ["FUGUE_BASE_SEED": badBase], fileID: "T/A.swift", line: 1
                )
            }
        }

        #expect(try parseSeedRange(environment: [:], count: 51_200) == 0...51_199)
        #expect(try parseSeedRange(environment: ["FUGUE_SEED_RANGE": "0-0"], count: 51_200) == 0...0)
        #expect(try parseSeedRange(environment: ["FUGUE_SEED_RANGE": "51199-51199"], count: 51_200) == 51_199...51_199)

        for badRange in [
            "", "0", "0-", "-10", "-1-5", "1--5", "1-2-3", "10-5",
            "0-51200", "51200-51200", " 0-10", "0-10 ", "a-b",
        ] {
            #expect(throws: SeedEnvironmentError.self) {
                _ = try parseSeedRange(environment: ["FUGUE_SEED_RANGE": badRange], count: 51_200)
            }
            #expect(throws: SeedEnvironmentError.self) {
                _ = try parseSeeds(
                    for: .phase, environment: ["FUGUE_SEED_RANGE": badRange], fileID: "T/A.swift", line: 1
                )
            }
        }

        // Fixed tiers ignore environment variables, and step ignores FUGUE_SEED_RANGE.
        let noisyEnv = ["FUGUE_BASE_SEED": "bad", "FUGUE_SEED_RANGE": "bad"]
        #expect(try parseSeeds(for: .push, environment: noisyEnv, fileID: "T/A.swift", line: 1) == Array(1...64))
        #expect(try parseSeeds(for: .merge, environment: noisyEnv, fileID: "T/A.swift", line: 1) == Array(1...256))
        let stepWithBadRange = try parseSeeds(
            for: .step, environment: ["FUGUE_BASE_SEED": "7", "FUGUE_SEED_RANGE": "bad"],
            fileID: "T/A.swift", line: 1
        )
        #expect(stepWithBadRange.count == 512)
    }

    @Test func soakShareCoversBothEndsAndThreeWaySplit() throws {
        let baseEnv = ["FUGUE_BASE_SEED": "7"]
        let whole = seeds(for: .phase, environment: baseEnv, fileID: "SoakTests/Soak.swift", line: 12)
        #expect(whole.count == 51_200)

        let first = try #require(whole.first)
        let last = try #require(whole.last)
        #expect(
            seeds(
                for: .phase, environment: ["FUGUE_BASE_SEED": "7", "FUGUE_SEED_RANGE": "0-0"],
                fileID: "SoakTests/Soak.swift", line: 12
            ) == [first]
        )
        #expect(
            seeds(
                for: .phase, environment: ["FUGUE_BASE_SEED": "7", "FUGUE_SEED_RANGE": "51199-51199"],
                fileID: "SoakTests/Soak.swift", line: 12
            ) == [last]
        )
        #expect(
            seeds(
                for: .phase, environment: ["FUGUE_BASE_SEED": "7", "FUGUE_SEED_RANGE": "0-51199"],
                fileID: "SoakTests/Soak.swift", line: 12
            ) == whole
        )

        let part1 = seeds(
            for: .phase, environment: ["FUGUE_BASE_SEED": "7", "FUGUE_SEED_RANGE": "0-17065"],
            fileID: "SoakTests/Soak.swift", line: 12
        )
        let part2 = seeds(
            for: .phase, environment: ["FUGUE_BASE_SEED": "7", "FUGUE_SEED_RANGE": "17066-34132"],
            fileID: "SoakTests/Soak.swift", line: 12
        )
        let part3 = seeds(
            for: .phase, environment: ["FUGUE_BASE_SEED": "7", "FUGUE_SEED_RANGE": "34133-51199"],
            fileID: "SoakTests/Soak.swift", line: 12
        )
        #expect(part1 + part2 + part3 == whole)

        // Two calls on the same line of one file produce the same seeds.
        let pair = (seeds(for: .step, environment: baseEnv), seeds(for: .step, environment: baseEnv))
        #expect(pair.0 == pair.1)
    }

    // MARK: TextGenerator

    @Test func textGeneratorRespectsZeroLimits() {
        let limits = GeneratorLimits(textCharacters: 0, largeCharacters: 0, largeShare: 0.5, shrinkSteps: 10)
        let textGenerator = TextGenerator(limits: limits)
        var generator = SeededGenerator(seed: 42)
        for _ in 0..<50 {
            #expect(textGenerator.text(using: &generator).isEmpty)
        }
    }

    @Test func textGeneratorRespectsZeroAndFullLargeShare() {
        let noLargeLimits = GeneratorLimits(textCharacters: 25, largeCharacters: 100, largeShare: 0.0, shrinkSteps: 10)
        let noLarge = TextGenerator(limits: noLargeLimits)
        var rngA = SeededGenerator(seed: 7)
        for _ in 0..<200 {
            #expect(noLarge.text(using: &rngA).count <= 25)
        }

        let alwaysLargeLimits = GeneratorLimits(textCharacters: 10, largeCharacters: 30, largeShare: 1.0, shrinkSteps: 10)
        let alwaysLarge = TextGenerator(limits: alwaysLargeLimits)
        var rngB = SeededGenerator(seed: 7)
        for _ in 0..<100 {
            let count = alwaysLarge.text(using: &rngB).count
            #expect(count > 10)
            #expect(count <= 30)
        }
    }

    // MARK: EditGenerator and AbstractEdit

    @Test func editGeneratorHandlesZeroCountAndZeroInitialLength() {
        let editGenerator = EditGenerator()
        var generator = SeededGenerator(seed: 11)
        #expect(editGenerator.edits(count: 0, textLength: 10, using: &generator).isEmpty)
        #expect(editGenerator.edits(count: -5, textLength: 10, using: &generator).isEmpty)

        let edits = editGenerator.edits(count: 300, textLength: 0, using: &generator)
        #expect(edits.count == 300)
        for edit in edits {
            if case .replace(let ranges, _, _, _) = edit {
                #expect(!ranges.isEmpty)
                #expect(ranges.allSatisfy { $0.lowerBound >= 0 && $0.lowerBound <= $0.upperBound })
                #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
            }
        }
    }

    @Test func abstractEditClampingHandlesNegativeLengthsAndPreservesMetadata() {
        let replace = AbstractEdit.replace(
            [-3..<2, 4..<10], with: "abc", author: .tool("Format"), undoneBy: .user
        )
        #expect(
            replace.clamped(toLength: 3)
                == .replace([0..<2, 3..<3], with: "abc", author: .tool("Format"), undoneBy: .user)
        )
        #expect(
            replace.clamped(toLength: -5)
                == .replace([0..<0, 0..<0], with: "abc", author: .tool("Format"), undoneBy: .user)
        )
        #expect(AbstractEdit.redo(.agent("Claude")).clamped(toLength: 0) == .redo(.agent("Claude")))
    }

    @Test func abstractEditRoundTripsThroughJSON() throws {
        let original: [AbstractEdit] = [
            .replace([0..<2, 5..<5], with: "繁體𠮷", author: .user, undoneBy: .user),
            .replace([1..<3], with: "", author: .tool("Lint"), undoneBy: .user),
            .undo(.agent("Claude")),
            .redo(.tool("Format")),
        ]
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode([AbstractEdit].self, from: data)
        #expect(decoded == original)
    }

    // MARK: Shrinking

    @Test func shrunkTextsHandlesEmptySingleAndMultiCharacterStrings() {
        #expect(shrunkTexts("").isEmpty)
        #expect(shrunkTexts("a") == [""])

        let two = shrunkTexts("ab")
        #expect(two.first == "")
        #expect(Set(two) == ["", "a", "b"])
        #expect(Set(two).count == two.count)
    }

    @Test func firstFailureShrinksTwoCharacterConditionOnLongString() throws {
        let prefix = String(repeating: "a", count: 80)
        let middle = String(repeating: "b", count: 80)
        let suffix = String(repeating: "c", count: 80)
        let failure = try #require(
            firstFailure(
                seeds: [1],
                generate: { _ in prefix + "X" + middle + "Y" + suffix },
                shrink: shrunkTexts,
                holds: { text in !(text.contains("X") && text.contains("Y")) }
            )
        )
        #expect(failure.input == "XY")
        #expect(!failure.reachedShrinkLimit)
    }

    @Test func firstFailureWithZeroShrinkStepsReportsLimitAccurately() throws {
        let limited = try #require(
            firstFailure(
                seeds: [1],
                shrinkSteps: 0,
                generate: { _ in "abc" },
                shrink: shrunkTexts,
                holds: { _ in false }
            )
        )
        #expect(limited.input == "abc")
        #expect(limited.reachedShrinkLimit)
        #expect(limited.message.contains("not fully shrunk"))

        let minimal = try #require(
            firstFailure(
                seeds: [1],
                shrinkSteps: 0,
                generate: { _ in "" },
                shrink: shrunkTexts,
                holds: { _ in false }
            )
        )
        #expect(minimal.input == "")
        #expect(!minimal.reachedShrinkLimit)
        #expect(!minimal.message.contains("not fully shrunk"))
    }

    @Test func shrunkEditsDropsStepsRangesAndShortensReplacementText() throws {
        #expect(shrunkEdits([]).isEmpty)

        let edits: [AbstractEdit] = [
            .replace([0..<0, 2..<2], with: "hello", author: .user, undoneBy: .user),
            .undo(.user),
            .replace([1..<2], with: "a!b", author: .agent("Claude"), undoneBy: .agent("Claude")),
        ]
        let candidates = shrunkEdits(edits)
        #expect(candidates.first == [])
        #expect(Set(candidates).count == candidates.count)
        #expect(
            candidates.contains([
                .replace([0..<0], with: "hello", author: .user, undoneBy: .user),
                .undo(.user),
                .replace([1..<2], with: "a!b", author: .agent("Claude"), undoneBy: .agent("Claude")),
            ])
        )

        let failure = try #require(
            firstFailure(
                seeds: [1],
                generate: { _ in edits },
                shrink: shrunkEdits,
                holds: { sequence in
                    !sequence.contains { edit in
                        if case .replace(_, let text, _, _) = edit {
                            return text.contains("!")
                        }
                        return false
                    }
                }
            )
        )
        #expect(failure.input == [.replace([1..<2], with: "!", author: .agent("Claude"), undoneBy: .agent("Claude"))])
        #expect(!failure.reachedShrinkLimit)
    }

    // MARK: Measurement

    @Test func percentile99HandlesEmptyAndExactBoundaries() {
        #expect(percentile99([]) == 0)
        #expect(percentile99((1...10).map(Double.init)) == 10)
        #expect(percentile99((1...101).map(Double.init)) == 100)
        #expect(percentile99((1...200).reversed().map(Double.init)) == 198)
        #expect(percentile99([4, 4, 4, 4]) == 4)
    }

    @Test func medianAveragesMiddleTwoValuesForEvenCounts() {
        #expect(median([]) == 0)
        #expect(median([10, 2]) == 6)
        #expect(median([4, 1, 3, 2]) == 2.5)
        #expect(median([9, 1, 5]) == 5)
    }

    @Test func runAttemptFallsBackToOneForInvalidValues() {
        #expect(runAttempt(environment: ["GITHUB_RUN_ATTEMPT": ""]) == 1)
        #expect(runAttempt(environment: ["GITHUB_RUN_ATTEMPT": "0"]) == 1)
        #expect(runAttempt(environment: ["GITHUB_RUN_ATTEMPT": "-2"]) == 1)
        #expect(runAttempt(environment: ["GITHUB_RUN_ATTEMPT": "two"]) == 1)
        #expect(runAttempt(environment: ["GITHUB_RUN_ATTEMPT": "2"]) == 2)
    }

    @Test func measuredResultFormattingAndSlowdownBoundaries() throws {
        let exactSlowdown = MeasuredResult(
            rule: "Sample rule 1", what: "edit", input: "small",
            runs: 100, rounds: [0.55, 0.60, 0.60, 0.70], target: 1.0, previous: 0.50
        )
        #expect(exactSlowdown.result == 0.60)
        #expect(exactSlowdown.passed)
        #expect(exactSlowdown.isSlower)
        let warning = try #require(exactSlowdown.warning)
        #expect(warning.hasPrefix("Warning: "))
        #expect(warning.contains("20%"))

        let zeroPrevious = MeasuredResult(
            rule: "Sample rule 1", what: "edit", input: "small",
            runs: 100, rounds: [0.50, 0.50, 0.50, 0.50], target: 1.0, previous: 0, attempt: 0
        )
        #expect(zeroPrevious.attempt == 1)
        #expect(!zeroPrevious.line.contains("attempt"))
        #expect(!zeroPrevious.isSlower)
        #expect(zeroPrevious.warning == nil)

        let failedTimeRerun = MeasuredResult(
            rule: "Sample rule 1", what: "edit", input: "small",
            runs: 100, rounds: [0.50, 1.25, 1.50, 2.00], target: 1.0, previous: 0.50, attempt: 2
        )
        #expect(failedTimeRerun.result == 1.375)
        #expect(!failedTimeRerun.passed)
        #expect(!failedTimeRerun.isSlower)
        #expect(failedTimeRerun.line.hasSuffix("target 1.00 ms, attempt 2, failed"))

        let failedBytes = MeasuredResult(
            rule: "Sample rule 2", what: "hold", input: "1 MB",
            bytes: 2_000_000, target: 1_000_000, previous: 1_000_000, attempt: 3
        )
        #expect(failedBytes.rounds.isEmpty)
        #expect(!failedBytes.passed)
        #expect(!failedBytes.isSlower)
        #expect(failedBytes.line.hasSuffix("2000000 bytes, target 1000000 bytes, attempt 3, failed"))
    }

    @Test func measureTimeAndMemoryRethrowErrorsAndPropagatePrevious() {
        struct SampleError: Error {}

        #expect(throws: SampleError.self) {
            _ = try measureTime(
                rule: "Sample rule 1", what: "fail", input: "none", target: 10, runs: 1, warmUps: 0
            ) {
                throw SampleError()
            }
        }

        #expect(throws: SampleError.self) {
            _ = try measureMemory(
                rule: "Sample rule 1", what: "fail", input: "none", target: 10
            ) { () throws -> Int in
                throw SampleError()
            }
        }

        let timed = measureTime(
            rule: "Sample rule 1", what: "noop", input: "none", target: 100, runs: 5, warmUps: 0, previous: 1.0
        ) {}
        #expect(timed.runs == 5)
        #expect(timed.rounds.count == 4)
        #expect(timed.previous == 1.0)
        #expect(timed.result == median(timed.rounds))
        #expect(timed.result >= 0)

        let memory = measureMemory(
            rule: "Sample rule 1", what: "tiny", input: "1 int", target: 50_000_000, previous: 1_000
        ) { 42 }
        #expect(memory.runs == 1)
        #expect(memory.rounds.isEmpty)
        #expect(memory.previous == 1_000)
        #expect(memory.result >= 0)
    }

    // MARK: Failure messages and known issues

    @Test func ruleLineParsesValidNamesAndRejectsInvalidForms() {
        #expect(ruleLine(testName: "fugueTextR2R10Check(seed:)") == "FugueText rules 2, 10 failed")
        #expect(ruleLine(testName: "sampleR1R2R3All()") == "Sample rules 1, 2, 3 failed")
        #expect(ruleLine(testName: "") == nil)
        #expect(ruleLine(testName: "SampleR1UppercaseSpec") == nil)
        #expect(ruleLine(testName: "R1MissingSpec") == nil)
        #expect(ruleLine(testName: "sampleR1") == nil)
        #expect(ruleLine(testName: "sampleR1lowercaseDescription") == nil)
    }

    @Test func knownIssueRunsPassingClosureNormally() {
        var value = 0
        knownIssue("FG-0", "non-failing path") {
            value = 42
        }
        #expect(value == 42)
    }

    @Test func knownIssueAbsorbsFailedExpectationWithoutStoppingBody() {
        let items = [1, 2]
        var reachedAfterExpect = false
        knownIssue("FG-0", "intermittent expectation") {
            #expect(items.count == 3)
            reachedAfterExpect = true
        }
        #expect(reachedAfterExpect)
    }
}
