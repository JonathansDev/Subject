import Foundation
import FugueMutateCore
import Synchronization
import Testing

@Suite struct TraceAndRunTests {
    private final class ScriptedRunner: ProcessRunning, Sendable {
        private let handler: @Sendable (ProcessRequest) throws -> ProcessOutcome
        private let recorded = Mutex<[ProcessRequest]>([])

        var requests: [ProcessRequest] {
            recorded.withLock { $0 }
        }

        init(_ handler: @escaping @Sendable (ProcessRequest) throws -> ProcessOutcome) {
            self.handler = handler
        }

        func run(_ request: ProcessRequest) throws -> ProcessOutcome {
            recorded.withLock { $0.append(request) }
            return try handler(request)
        }
    }

    private func makeTempWorkspace(
        source: String,
        sourcePath: String = FindingTests.samplePath,
        testFiles: [String: String] = [:]
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "fugue-mutate-run-test-\(UUID().uuidString)")
        let sourceURL = dir.appending(path: sourcePath)
        try FileManager.default.createDirectory(
            at: sourceURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try source.write(to: sourceURL, atomically: true, encoding: .utf8)
        for (relative, content) in testFiles {
            let fileURL = dir.appending(path: relative)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return dir
    }

    // MARK: - Coverage Reader

    @Test func coverageReaderSpansMultiLineExecutedRegionsAndSkipsGaps() throws {
        let root = "/tmp/Repo"
        let json = """
            {
              "data": [
                {
                  "files": [
                    {
                      "filename": "/private/tmp/Repo/Sources/Sample/Sample.swift",
                      "segments": [
                        [5, 45, 1, true, true, false],
                        [6, 39, 0, true, true, false],
                        [6, 56, 1, true, false, false],
                        [10, 1, 0, false, false, false],
                        [12, 1, 1, true, false, true],
                        [14, 1, 0, false, false, false]
                      ]
                    },
                    {
                      "filename": "/tmp/Repo/Sources/Other/Other.swift",
                      "segments": [
                        [1, 1, 1, true, true, false],
                        [2, 1, 0, false, false, false]
                      ]
                    }
                  ]
                }
              ]
            }
            """
        let lines = try CoverageReader.coveredLines(from: json, root: root, module: "Sample")
        #expect(lines == ["Sources/Sample/Sample.swift": [5, 6, 7, 8, 9]])
    }

    // MARK: - Tracer

    @Test func tracerMarksKnownIssueAndFailingTestsUnusableAndErrorsOnZeroMatches() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }

        let samplePath = root.appending(path: FindingTests.samplePath).path(percentEncoded: false)
        let coverageJSON = """
            {"data":[{"files":[{"filename":"\(samplePath)","segments":[[5,1,1,true,true,false],[10,1,0,false,false,false]]}]}]}
            """

        let runner = ScriptedRunner { request in
            if request.arguments.first == "test", request.arguments.contains("list") {
                return ProcessOutcome(
                    exitCode: 0,
                    output: """
                        SampleTests.SuiteA/passingTest()
                        SampleTests.SuiteA/knownIssueTest()
                        SampleTests.SuiteA/failingTest()
                        """,
                    seconds: 0.05
                )
            }
            if request.arguments.first == "test", let filterIndex = request.arguments.firstIndex(of: "--filter") {
                let filter = request.arguments[filterIndex + 1]
                if let profile = request.environmentOverrides["LLVM_PROFILE_FILE"] ?? nil {
                    let profPath = profile.replacingOccurrences(of: "%p", with: "1")
                    _ = FileManager.default.createFile(atPath: profPath, contents: Data("raw".utf8))
                }
                if filter.contains("passingTest") {
                    return ProcessOutcome(
                        exitCode: 0,
                        output: "◇ Test passingTest() started.\n✔ Test passingTest() passed.\n",
                        seconds: 0.2
                    )
                }
                if filter.contains("knownIssueTest") {
                    return ProcessOutcome(
                        exitCode: 0,
                        output: "◇ Test knownIssueTest() started.\n✘ Test knownIssueTest() recorded a known issue.\n",
                        seconds: 0.3
                    )
                }
                return ProcessOutcome(
                    exitCode: 1,
                    output: "◇ Test failingTest() started.\n✘ Test failingTest() failed.\n",
                    seconds: 0.4
                )
            }
            if request.arguments.first == "llvm-profdata" {
                return ProcessOutcome(exitCode: 0, output: "", seconds: 0.01)
            }
            if request.arguments.first == "llvm-cov" {
                return ProcessOutcome(exitCode: 0, output: coverageJSON, seconds: 0.01)
            }
            return ProcessOutcome(exitCode: 0, output: "", seconds: 0.01)
        }

        let tracer = MutantTracer(runner: runner, testBinaryOverride: "/fake/SamplePackageTests")
        let entries = try tracer.trace(root: root.path(percentEncoded: false), module: "Sample", logURL: nil)
        #expect(entries.count == 3)
        #expect(entries[0].usable == true)
        #expect(entries[0].lines["Sources/Sample/Sample.swift"] == [5, 6, 7, 8, 9])
        #expect(entries[1].knownIssue == true)
        #expect(entries[1].usable == false)
        #expect(entries[2].passed == false)
        #expect(entries[2].usable == false)

        // Filter matching zero tests must fail the tool rather than silently passing.
        let zeroMatchRunner = ScriptedRunner { request in
            if request.arguments.contains("list") {
                return ProcessOutcome(exitCode: 0, output: "SampleTests.SuiteA/missing()\n", seconds: 0.01)
            }
            return ProcessOutcome(exitCode: 0, output: "Test run with 0 tests passed.\n", seconds: 0.01)
        }
        let failingTracer = MutantTracer(runner: zeroMatchRunner, testBinaryOverride: "/fake/bin")
        #expect(throws: MutateToolError.self) {
            _ = try failingTracer.trace(root: root.path(percentEncoded: false), module: "Sample", logURL: nil)
        }
    }

    // MARK: - Runner Scenarios

    @Test func hangCrashKnownIssueAndUncoveredBehavePerContract() throws {
        let root = try makeTempWorkspace(
            source: FindingTests.sampleSource,
            testFiles: [
                "Tests/SampleTests/Suite.swift": """
                    import Testing
                    @Suite struct Suite {
                        @Test func testHang() {}
                        @Test func testCrash() {}
                        @Test func testKnownIssue() {}
                    }
                    """
            ]
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath)
            .map { $0.withCompiles(true) }
        // Line 3: no test -> survives.
        // Line 5: testHang -> hangs -> caught with timedOut == true.
        // Line 6: testKnownIssue (usable == false) -> does NOT catch -> survives.
        // Line 7: testCrash -> signal crash -> caught with timedOut == nil.
        let trace = [
            TraceEntry(
                test: "SampleTests.Suite/testHang()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 15.0,
                lines: [FindingTests.samplePath: [5]]
            ),
            TraceEntry(
                test: "SampleTests.Suite/testKnownIssue()",
                passed: true,
                knownIssue: true,
                usable: false,
                seconds: 1.0,
                lines: [FindingTests.samplePath: [6]]
            ),
            TraceEntry(
                test: "SampleTests.Suite/testCrash()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 1.0,
                lines: [FindingTests.samplePath: [7]]
            ),
        ]

        let fakeRunner = ScriptedRunner { request in
            let mutantNum = request.environmentOverrides["FUGUE_MUTANT"] ?? nil
            if mutantNum == "2" {
                // Mutant #2 on line 5 hangs.
                return ProcessOutcome(exitCode: 124, timedOut: true, output: "", seconds: 45.0)
            }
            if mutantNum == "6" {
                // Mutant #6 on line 7 crashes by signal.
                return ProcessOutcome(exitCode: 134, terminatedBySignal: true, output: "", seconds: 0.2)
            }
            return ProcessOutcome(exitCode: 0, output: "◇ Test unknown() started.\n", seconds: 0.1)
        }

        let runner = MutantRunner(runner: fakeRunner)
        let summary = try runner.run(
            root: root.path(percentEncoded: false),
            plan: plan,
            trace: trace,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: nil,
            previousResults: [],
            outputURL: nil,
            logURL: nil
        )

        let byNumber = Dictionary(uniqueKeysWithValues: summary.results.map { ($0.number, $0) })
        // Line 3 (mutant #1): no test through the line -> survived.
        #expect(byNumber[1]?.result == .survived)
        #expect(byNumber[1]?.tests.isEmpty == true)

        // Line 5 (mutant #2): hang -> caught, timedOut == true, timeout = max(30, 3 * 15) = 45.
        #expect(byNumber[2]?.result == .caught)
        #expect(byNumber[2]?.timedOut == true)
        #expect(byNumber[2]?.caughtBy == "SampleTests.Suite/testHang()")
        let hangRequest = fakeRunner.requests.first { ($0.environmentOverrides["FUGUE_MUTANT"] ?? nil) == "2" }
        #expect(hangRequest?.timeoutSeconds == 45.0)
        #expect(hangRequest?.isolateProcessGroup == true)
        #expect((hangRequest?.environmentOverrides["FUGUE_TIER"] ?? nil) == "push")

        // Line 6 (mutants #3, #4, #5): only known-issue test -> survives, never runs that test.
        #expect(byNumber[3]?.result == .survived)
        #expect(byNumber[3]?.tests == ["SampleTests.Suite/testKnownIssue()"])
        #expect(byNumber[4]?.result == .survived)
        #expect(byNumber[5]?.result == .survived)

        // Line 7 (mutant #6): crash -> caught, timedOut absent, timeout = max(30, 3 * 1) = 30.
        #expect(byNumber[6]?.result == .caught)
        #expect(byNumber[6]?.timedOut == nil)
        #expect(byNumber[6]?.caughtBy == "SampleTests.Suite/testCrash()")
        let crashRequest = fakeRunner.requests.first { ($0.environmentOverrides["FUGUE_MUTANT"] ?? nil) == "6" }
        #expect(crashRequest?.timeoutSeconds == 30.0)
    }

    @Test func unmatchedFilterDuringRunIsToolErrorNotCaughtMutant() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = Array(MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath).prefix(1))
            .map { $0.withCompiles(true) }
        let trace = [
            TraceEntry(
                test: "SampleTests.Suite/check()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [FindingTests.samplePath: [3]]
            )
        ]
        let fakeRunner = ScriptedRunner { _ in
            ProcessOutcome(exitCode: 0, output: "Test run with 0 tests passed.\n", seconds: 0.05)
        }
        let runner = MutantRunner(runner: fakeRunner)
        #expect(throws: MutateToolError.self) {
            _ = try runner.run(
                root: root.path(percentEncoded: false),
                plan: plan,
                trace: trace,
                generation: "xcode-27",
                share: try MutantShare(index: 1, total: 1),
                minutes: nil,
                previousResults: [],
                outputURL: nil,
                logURL: nil
            )
        }
    }

    @Test func timeBudgetStopsStartingNewMutantsAndWritesNotRun() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath)
            .map { $0.withCompiles(true) }
        let trace = [
            TraceEntry(
                test: "SampleTests.Suite/all()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [FindingTests.samplePath: Array(1...10)]
            )
        ]

        // Advance simulated clock by 35 seconds per check; with minutes = 1 (60s), only 2 mutants start.
        let ticks = Mutex<Int>(0)
        let fakeRunner = ScriptedRunner { _ in
            ProcessOutcome(exitCode: 1, output: "◇ Test all() started.\n✘ Test all() failed.\n", seconds: 0.1)
        }
        let runner = MutantRunner(runner: fakeRunner) {
            ticks.withLock { count in
                let value = Double(count) * 35.0
                count += 1
                return value
            }
        }
        let summary = try runner.run(
            root: root.path(percentEncoded: false),
            plan: plan,
            trace: trace,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: 1,
            previousResults: [],
            outputURL: nil,
            logURL: nil
        )
        #expect(summary.caught == 2)
        #expect(summary.notRun == 7)
        #expect(fakeRunner.requests.count == 2)
    }

    @Test func sharesPartitionEveryMutantExactlyOnce() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath)
            .map { $0.withCompiles(true) }
        let fakeRunner = ScriptedRunner { _ in
            ProcessOutcome(exitCode: 0, output: "", seconds: 0)
        }
        let runner = MutantRunner(runner: fakeRunner)

        var seenNumbers: [Int] = []
        for part in 1...3 {
            let summary = try runner.run(
                root: root.path(percentEncoded: false),
                plan: plan,
                trace: [],
                generation: "xcode-27",
                share: try MutantShare(index: part, total: 3),
                minutes: nil,
                previousResults: [],
                outputURL: nil,
                logURL: nil
            )
            #expect(summary.results.count == 3)
            seenNumbers.append(contentsOf: summary.results.map(\.number))
        }
        #expect(seenNumbers.sorted() == Array(1...9))
    }

    @Test func changingOneFunctionRerunsOnlyThatFunctionsMutants() throws {
        let sourceV1 = """
            struct Two {
                func first(_ x: Int) -> Bool {
                    return x > 0
                }

                func second(_ y: Int) -> Bool {
                    return y < 10
                }
            }
            """
        let sourceV2 = """
            struct Two {
                func first(_ x: Int) -> Bool {
                    let adjusted = x + 1
                    return adjusted > 0
                }

                func second(_ y: Int) -> Bool {
                    return y < 10
                }
            }
            """
        let testFiles = [
            "Tests/TwoTests/TwoTests.swift": """
                import Testing
                @Suite struct TwoTests {
                    @Test func testFirst() {}
                    @Test func testSecond() {}
                }
                """,
            "Tests/TwoTests/Helpers.swift": "func sharedHelper() -> Int { 42 }\n",
        ]
        let filePath = "Sources/Two/Two.swift"

        // First run (on switched V1 source, just as CI runs after `build`).
        let planV1 = MutantFinder.findMutants(in: sourceV1, path: filePath).map { $0.withCompiles(true) }
        let switchedV1 = MutantRewriter.rewrite(source: sourceV1, path: filePath, plan: planV1)
        let rootV1 = try makeTempWorkspace(source: switchedV1, sourcePath: filePath, testFiles: testFiles)
        defer { try? FileManager.default.removeItem(at: rootV1) }

        let traceV1 = [
            TraceEntry(
                test: "TwoTests.TwoTests/testFirst()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [filePath: [2, 3]]
            ),
            TraceEntry(
                test: "TwoTests.TwoTests/testSecond()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [filePath: [6, 7]]
            ),
        ]
        let runnerV1 = ScriptedRunner { request in
            let filterIndex = request.arguments.firstIndex(of: "--filter")
            let filter = filterIndex.map { request.arguments[$0 + 1] } ?? ""
            let name = filter.contains("testFirst") ? "testFirst" : "testSecond"
            return ProcessOutcome(
                exitCode: 1,
                output: "◇ Test \(name)() started.\n✘ Test \(name)() failed.\n",
                seconds: 0.1
            )
        }
        let run1 = try MutantRunner(runner: runnerV1).run(
            root: rootV1.path(percentEncoded: false),
            plan: planV1,
            trace: traceV1,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: nil,
            previousResults: [],
            outputURL: nil,
            logURL: nil
        )
        #expect(run1.results.count == 2)
        #expect(runnerV1.requests.count == 2)

        // Second run: `first` changed (adding a line and shifting `second` down and renumbering it).
        let planV2 = MutantFinder.findMutants(in: sourceV2, path: filePath).map { $0.withCompiles(true) }
        let switchedV2 = MutantRewriter.rewrite(source: sourceV2, path: filePath, plan: planV2)
        let rootV2 = try makeTempWorkspace(source: switchedV2, sourcePath: filePath, testFiles: testFiles)
        defer { try? FileManager.default.removeItem(at: rootV2) }

        let traceV2 = [
            TraceEntry(
                test: "TwoTests.TwoTests/testFirst()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [filePath: [2, 3, 4]]
            ),
            TraceEntry(
                test: "TwoTests.TwoTests/testSecond()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [filePath: [7, 8]]
            ),
        ]
        let runnerV2 = ScriptedRunner { request in
            let filterIndex = request.arguments.firstIndex(of: "--filter")
            let filter = filterIndex.map { request.arguments[$0 + 1] } ?? ""
            let name = filter.contains("testFirst") ? "testFirst" : "testSecond"
            return ProcessOutcome(
                exitCode: 1,
                output: "◇ Test \(name)() started.\n✘ Test \(name)() failed.\n",
                seconds: 0.1
            )
        }
        let run2 = try MutantRunner(runner: runnerV2).run(
            root: rootV2.path(percentEncoded: false),
            plan: planV2,
            trace: traceV2,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: nil,
            previousResults: run1.results,
            outputURL: nil,
            logURL: nil
        )

        let firstMutantsCount = planV2.filter { $0.function == "Two.first(_:)" }.count
        let secondMutantsCount = planV2.filter { $0.function == "Two.second(_:)" }.count
        #expect(firstMutantsCount == 3) // return, + 1, >
        #expect(secondMutantsCount == 1) // <
        #expect(run2.reused == secondMutantsCount)
        // Only `first`'s mutants were executed; `second` was reused from run1!
        #expect(runnerV2.requests.count == firstMutantsCount)
        let executedTests = runnerV2.requests.compactMap { req -> String? in
            guard let idx = req.arguments.firstIndex(of: "--filter"), idx + 1 < req.arguments.count else { return nil }
            return req.arguments[idx + 1]
        }
        #expect(executedTests.allSatisfy { $0.contains("testFirst") })
    }

    @Test func cliOutputNeverLeaksPathsOrNames() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }
        let outFile = root.appending(path: "out/plan.jsonl").path(percentEncoded: false)

        let ok = FugueMutateCLI.run(arguments: [
            "plan", "--module", "Sample", "--out", outFile, "--root", root.path(percentEncoded: false),
        ])
        #expect(ok.exitCode == 0)
        #expect(ok.stdout == "Planned 9 mutants.\n")
        #expect(!ok.stdout.contains("Sample"))
        #expect(!ok.stdout.contains("/"))

        let missing = FugueMutateCLI.run(arguments: [
            "plan", "--module", "SecretCoreName", "--out", outFile, "--root", root.path(percentEncoded: false),
        ])
        #expect(missing.exitCode == 2)
        #expect(!missing.stderr.contains("SecretCoreName"))
        #expect(!missing.stderr.contains("/"))
    }

    @Test func catchCountOrdersTestsAndStreamsResultsWithoutFalseTimedOutField() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = Array(MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath).prefix(2))
            .map { $0.withCompiles(true) }
        // Both tests cover line 3 and line 5; testB catches mutant 1 while testA passes.
        // On mutant 2, testB must run first because it has caught more mutants so far,
        // and execution must stop after testB catches mutant 2 without running testA.
        let trace = [
            TraceEntry(
                test: "SampleTests.Suite/testA()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [FindingTests.samplePath: [3, 5]]
            ),
            TraceEntry(
                test: "SampleTests.Suite/testB()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.2,
                lines: [FindingTests.samplePath: [3, 5]]
            ),
        ]

        let fakeRunner = ScriptedRunner { request in
            let filterIndex = request.arguments.firstIndex(of: "--filter")
            let filter = filterIndex.map { request.arguments[$0 + 1] } ?? ""
            if filter.contains("testA") {
                return ProcessOutcome(
                    exitCode: 0,
                    output: "◇ Test testA() started.\n✔ Test testA() passed.\n",
                    seconds: 0.1
                )
            }
            return ProcessOutcome(
                exitCode: 1,
                output: "◇ Test testB() started.\n✘ Test testB() failed.\n",
                seconds: 0.2
            )
        }

        let resultsURL = root.appending(path: "out/results.jsonl")
        let summary = try MutantRunner(runner: fakeRunner).run(
            root: root.path(percentEncoded: false),
            plan: plan,
            trace: trace,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: nil,
            previousResults: [],
            outputURL: resultsURL,
            logURL: nil
        )
        #expect(summary.caught == 2)
        // Mutant 1 ran testA then testB (2 calls); mutant 2 ran only testB (1 call) -> 3 total.
        #expect(fakeRunner.requests.count == 3)
        let thirdFilter = fakeRunner.requests[2].arguments.last ?? ""
        #expect(thirdFilter.contains("testB"))

        let jsonl = try String(contentsOf: resultsURL, encoding: .utf8)
        #expect(!jsonl.contains("\"timedOut\""))
        let decoded = try JSONLines.decode(MutantResult.self, from: jsonl)
        #expect(decoded.count == 2)
        #expect(decoded.allSatisfy { $0.caughtBy == "SampleTests.Suite/testB()" })
    }

    @Test func runnerNonZeroExitRequiresStartedOrCrashOutput() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = Array(MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath).prefix(1))
            .map { $0.withCompiles(true) }
        let trace = [
            TraceEntry(
                test: "SampleTests.Suite/check()",
                passed: true,
                knownIssue: false,
                usable: true,
                seconds: 0.1,
                lines: [FindingTests.samplePath: [3]]
            )
        ]

        // 1. Test started and exited non-zero -> caught.
        let startedRunner = ScriptedRunner { _ in
            ProcessOutcome(
                exitCode: 1,
                output: "◇ Test check() started.\n✘ Test check() failed.\n",
                seconds: 0.1
            )
        }
        let startedSummary = try MutantRunner(runner: startedRunner).run(
            root: root.path(percentEncoded: false),
            plan: plan,
            trace: trace,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: nil,
            previousResults: [],
            outputURL: nil,
            logURL: nil
        )
        #expect(startedSummary.caught == 1)
        #expect(startedSummary.results[0].caughtBy == "SampleTests.Suite/check()")
        #expect(startedSummary.results[0].timedOut == nil)

        // 2a. Test process crashed before starting ("Fatal error") -> caught.
        let fatalRunner = ScriptedRunner { _ in
            ProcessOutcome(
                exitCode: 1,
                output: "Swift/ContiguousArrayBuffer.swift:600: Fatal error: Index out of range\n",
                seconds: 0.1
            )
        }
        let fatalSummary = try MutantRunner(runner: fatalRunner).run(
            root: root.path(percentEncoded: false),
            plan: plan,
            trace: trace,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: nil,
            previousResults: [],
            outputURL: nil,
            logURL: nil
        )
        #expect(fatalSummary.caught == 1)
        #expect(fatalSummary.results[0].caughtBy == "SampleTests.Suite/check()")
        #expect(fatalSummary.results[0].timedOut == nil)

        // 2b. Test process crashed before starting (SwiftPM "unexpected signal code") -> caught.
        let signalOutputRunner = ScriptedRunner { _ in
            ProcessOutcome(
                exitCode: 1,
                output: "error: Exited with unexpected signal code 4\n",
                seconds: 0.1
            )
        }
        let signalSummary = try MutantRunner(runner: signalOutputRunner).run(
            root: root.path(percentEncoded: false),
            plan: plan,
            trace: trace,
            generation: "xcode-27",
            share: try MutantShare(index: 1, total: 1),
            minutes: nil,
            previousResults: [],
            outputURL: nil,
            logURL: nil
        )
        #expect(signalSummary.caught == 1)
        #expect(signalSummary.results[0].caughtBy == "SampleTests.Suite/check()")
        #expect(signalSummary.results[0].timedOut == nil)

        // 3. `swift test` failed for its own reason (missing binary / lock) -> tool error.
        let brokenRunner = ScriptedRunner { _ in
            ProcessOutcome(
                exitCode: 1,
                output: "error: could not find test executable; build the package first\n",
                seconds: 0.05
            )
        }
        #expect(throws: MutateToolError.self) {
            _ = try MutantRunner(runner: brokenRunner).run(
                root: root.path(percentEncoded: false),
                plan: plan,
                trace: trace,
                generation: "xcode-27",
                share: try MutantShare(index: 1, total: 1),
                minutes: nil,
                previousResults: [],
                outputURL: nil,
                logURL: nil
            )
        }
    }

    /// `swift test` once lost every line between the start of the run and a test's end.
    @Test func aTestThatLostItsStartLineStillCounts() {
        let id = "SampleTests.S/seeded(seed:)"
        func output(_ line: String) -> String { "◇ Test run started.\n\(line)\n✔ Test run with 1 test in 1 suite passed" }
        let passed = output("✔ Test seeded(seed:) with 64 test cases passed after 0.273 seconds.")
        #expect(TestOutputParser.classifyTestOutput(passed, testID: id).started)
        let failed = output("✘ Test seeded(seed:) with 64 test cases failed after 0.273 seconds with 1 issue.")
        #expect(TestOutputParser.classifyTestOutput(failed, testID: id).started)
        let skipped = TestOutputParser.classifyTestOutput(output("➜ Test seeded(seed:) skipped."), testID: id)
        #expect(!skipped.started && skipped.skipped)
        let another = TestOutputParser.classifyTestOutput(output("✔ Test unseeded(seed:) passed after 0.1 seconds."), testID: id)
        #expect(!another.matched)
    }

    @Test func tracerNonZeroExitRequiresStartedOrCrashOutput() throws {
        let root = try makeTempWorkspace(source: FindingTests.sampleSource)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1 & 2: started failure, "Fatal error" crash, and "unexpected signal code" crash all
        // produce unusable failed TraceEntries without failing the tool.
        let crashAndFailRunner = ScriptedRunner { request in
            if request.arguments.contains("list") {
                return ProcessOutcome(
                    exitCode: 0,
                    output: """
                        SampleTests.Suite/startedFail()
                        SampleTests.Suite/fatalCrash()
                        SampleTests.Suite/signalCrash()
                        """,
                    seconds: 0.02
                )
            }
            let filterIndex = request.arguments.firstIndex(of: "--filter")
            let filter = filterIndex.map { request.arguments[$0 + 1] } ?? ""
            if filter.contains("startedFail") {
                return ProcessOutcome(
                    exitCode: 1,
                    output: "◇ Test startedFail() started.\n✘ Test startedFail() failed.\n",
                    seconds: 0.1
                )
            }
            if filter.contains("fatalCrash") {
                return ProcessOutcome(
                    exitCode: 1,
                    output: "Fatal error: argument builder crashed\n",
                    seconds: 0.1
                )
            }
            return ProcessOutcome(
                exitCode: 1,
                output: "error: Exited with unexpected signal code 6\n",
                seconds: 0.1
            )
        }
        let entries = try MutantTracer(runner: crashAndFailRunner, testBinaryOverride: "/fake/bin")
            .trace(root: root.path(percentEncoded: false), module: "Sample", logURL: nil)
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { !$0.passed && !$0.usable })

        // 3. `swift test` failed before the test started without a crash -> tool error.
        let toolFailureRunner = ScriptedRunner { request in
            if request.arguments.contains("list") {
                return ProcessOutcome(exitCode: 0, output: "SampleTests.Suite/check()\n", seconds: 0.02)
            }
            return ProcessOutcome(
                exitCode: 1,
                output: "error: another instance of SwiftPM is already running\n",
                seconds: 0.05
            )
        }
        #expect(throws: MutateToolError.self) {
            _ = try MutantTracer(runner: toolFailureRunner, testBinaryOverride: "/fake/bin")
                .trace(root: root.path(percentEncoded: false), module: "Sample", logURL: nil)
        }
    }
}
