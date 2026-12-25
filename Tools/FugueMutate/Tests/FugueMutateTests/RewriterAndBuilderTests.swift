import Foundation
import FugueMutateCore
import SwiftParser
import SwiftSyntax
import Synchronization
import Testing

@Suite struct RewriterAndBuilderTests {
    private static func tokenStream(of source: String) -> [String] {
        let tree = Parser.parse(source: source)
        return tree.tokens(viewMode: .sourceAccurate).map(\.text)
    }

    @Test func switchedSampleParsesAndMatchesOriginalWhenStripped() {
        let plan = MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath)
        let switched = MutantRewriter.rewrite(
            source: FindingTests.sampleSource,
            path: FindingTests.samplePath,
            plan: plan
        )
        let parsed = Parser.parse(source: switched)
        #expect(!parsed.hasError)
        #expect(switched.contains("__fugueMutant == 1"))
        #expect(switched.contains("__fugueMutant == 2"))
        #expect(switched.contains("__fugueMutant != 6"))
        #expect(switched.contains("__fugueMutant != 7"))

        // Line count must not shift.
        let originalLines = FindingTests.sampleSource.split(separator: "\n", omittingEmptySubsequences: false).count
        let switchedLines = switched.split(separator: "\n", omittingEmptySubsequences: false).count
        #expect(switchedLines == originalLines)

        let stripped = MutantRewriter.stripSwitches(from: switched)
        #expect(Self.tokenStream(of: stripped) == Self.tokenStream(of: FindingTests.sampleSource))
    }

    @Test func switchedComplexExpressionsParseAndPreserveLineNumbers() {
        let source = """
            struct Complex {
                func compute(_ a: Int, _ b: Int, _ flag: Bool) async throws -> Int {
                    if a == 0
                        && b > 1
                        && flag {
                        var total = a + 1
                        try await notify(total - 1)
                        total += b
                        return total
                    }
                    return 0
                }

                func notify(_ x: Int) async throws {}

                func implicitReturn(_ x: Int) -> Int {
                    helper(x + 1)
                }

                func helper(_ x: Int) -> Int { x }
            }
            """
        let path = "Sources/Sample/Complex.swift"
        let plan = MutantFinder.findMutants(in: source, path: path)
        // `implicitReturn` has 1 statement returning Int, so `helper(x + 1)` must not get a `skip` mutant.
        let implicitSkips = plan.filter { $0.function == "Complex.implicitReturn(_:)" && $0.kind == .skip }
        #expect(implicitSkips.isEmpty)

        let switched = MutantRewriter.rewrite(source: source, path: path, plan: plan)
        let parsed = Parser.parse(source: switched)
        #expect(!parsed.hasError)

        let originalLines = source.split(separator: "\n", omittingEmptySubsequences: false).count
        let switchedLines = switched.split(separator: "\n", omittingEmptySubsequences: false).count
        #expect(switchedLines == originalLines)

        let stripped = MutantRewriter.stripSwitches(from: switched)
        #expect(Self.tokenStream(of: stripped) == Self.tokenStream(of: source))
    }

    @Test func resultBuilderSkipsStatementsAndEarlyReturn() {
        let source = """
            struct DSL {
                @ViewBuilder
                func body(_ flag: Bool) -> Int {
                    render(flag)
                    render(!flag)
                }

                func render(_ flag: Bool) {}
            }
            """
        let plan = MutantFinder.findMutants(in: source, path: "Sources/Sample/DSL.swift")
        #expect(plan.filter { $0.kind == .return || $0.kind == .skip }.isEmpty)
    }

    @Test func switchFileParsesCleanly() {
        let parsed = Parser.parse(source: MutantRewriter.switchFileContent)
        #expect(!parsed.hasError)
        #expect(MutantRewriter.switchFileContent.contains("FUGUE_MUTANT"))
        #expect(!MutantRewriter.switchFileContent.contains("nonisolated(unsafe)"))
    }

    @Test func removeTreatAllWarningsStripsSettingAndStaysValidSwift() {
        let manifest = """
            // swift-tools-version: 6.2
            import PackageDescription

            let settings: [SwiftSetting] = [
                .strictMemorySafety(),
                .treatAllWarnings(as: .error),
            ]
            """
        let cleaned = MutantRewriter.removeTreatAllWarnings(from: manifest)
        #expect(!cleaned.contains("treatAllWarnings"))
        #expect(cleaned.contains(".strictMemorySafety()"))
        #expect(!Parser.parse(source: cleaned).hasError)
    }

    /// Whether `content` holds the switch of mutant `number`, and not only that of one whose number begins with it.
    private static func holdsSwitch(ofSkipped number: Int, in content: String) -> Bool {
        content.ranges(of: "__fugueMutant != \(number)").contains { range in
            range.upperBound == content.endIndex || !content[range.upperBound].isNumber
        }
    }

    private final class FakeBuildRunner: ProcessRunning, Sendable {
        let root: URL
        let watchedPath: String
        let failingPredicate: @Sendable (String) -> String?
        private let recordedCalls = Mutex<[ProcessRequest]>([])

        var calls: [ProcessRequest] {
            recordedCalls.withLock { $0 }
        }

        init(
            root: URL,
            watchedPath: String = FindingTests.samplePath,
            failingPredicate: @escaping @Sendable (String) -> String?
        ) {
            self.root = root
            self.watchedPath = watchedPath
            self.failingPredicate = failingPredicate
        }

        func run(_ request: ProcessRequest) throws -> ProcessOutcome {
            recordedCalls.withLock { $0.append(request) }
            let fileURL = root.appending(path: watchedPath)
            let contents = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            if let errorOutput = failingPredicate(contents) {
                return ProcessOutcome(exitCode: 1, output: errorOutput, seconds: 0.1)
            }
            return ProcessOutcome(exitCode: 0, output: "Build complete!", seconds: 0.1)
        }
    }

    private func makeTempPackage(
        source: String = FindingTests.sampleSource,
        path: String = FindingTests.samplePath
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "fugue-mutate-build-test-\(UUID().uuidString)")
        let fileURL = dir.appending(path: path)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try source.write(to: fileURL, atomically: true, encoding: .utf8)
        let manifest = """
            // swift-tools-version: 6.2
            import PackageDescription
            let settings: [SwiftSetting] = [.strictMemorySafety(), .treatAllWarnings(as: .error)]
            """
        try manifest.write(to: dir.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        return dir
    }

    @Test func buildRemovesDirectlyMappedNonCompilingMutants() throws {
        let root = try makeTempPackage()
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath)
        // Mutant 6 is on line 7 (`count += value`). Simulate a compiler error on line 7 whenever mutant 6 is present.
        let runner = FakeBuildRunner(root: root) { content in
            if content.contains("__fugueMutant != 6") {
                return "\(root.path(percentEncoded: false))/\(FindingTests.samplePath):7:9: error: simulated error\n"
            }
            return nil
        }

        let builder = MutantBuilder(runner: runner)
        let summary = try builder.build(
            root: root.path(percentEncoded: false),
            plan: plan,
            flags: ["-Xswiftc", "-F", "-Xswiftc", "/dev/null"],
            logURL: nil
        )
        #expect(summary.compiledCount == 8)
        #expect(summary.notCompiledCount == 1)
        #expect(summary.plan[5].compiles == false)
        for index in summary.plan.indices where index != 5 {
            #expect(summary.plan[index].compiles == true)
        }
        #expect(summary.builds == 2)
        // Verify flags were forwarded and treatAllWarnings was removed.
        #expect(runner.calls[0].arguments.contains("--enable-code-coverage"))
        #expect(runner.calls[0].arguments.contains("-Xswiftc"))
        let manifestAfter = try String(contentsOf: root.appending(path: "Package.swift"), encoding: .utf8)
        #expect(!manifestAfter.contains("treatAllWarnings"))
        let switchURL = root.appending(path: "Sources/Sample/\(MutantPlanner.switchFileName)")
        #expect(FileManager.default.fileExists(atPath: switchURL.path(percentEncoded: false)))
    }

    @Test func buildHalvesToIsolateUnmappedTypeCheckErrorWithoutDroppingOthers() throws {
        let root = try makeTempPackage()
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath)
        // Simulate mutant #1 (line 3 declaration) causing an error reported on line 18 (no mutant on line 18).
        let runner = FakeBuildRunner(root: root) { content in
            if content.contains("__fugueMutant == 1") {
                return "\(root.path(percentEncoded: false))/\(FindingTests.samplePath):18:1: error: type mismatch\n"
            }
            return nil
        }

        let builder = MutantBuilder(runner: runner)
        let summary = try builder.build(
            root: root.path(percentEncoded: false),
            plan: plan,
            flags: [],
            logURL: nil
        )
        #expect(summary.compiledCount == 8)
        #expect(summary.notCompiledCount == 1)
        #expect(summary.plan[0].compiles == false)
        for index in 1..<summary.plan.count {
            #expect(summary.plan[index].compiles == true)
        }
    }

    @Test func buildHalvesToIsolateMultipleGuiltyMutantsInTestFileError() throws {
        let root = try makeTempPackage()
        defer { try? FileManager.default.removeItem(at: root) }

        let plan = MutantFinder.findMutants(in: FindingTests.sampleSource, path: FindingTests.samplePath)
        // Simulate mutants #2 and #8 breaking a test file (not in plan).
        let runner = FakeBuildRunner(root: root) { content in
            if content.contains("__fugueMutant == 2") || content.contains("__fugueMutant == 8") {
                return "\(root.path(percentEncoded: false))/Tests/SampleTests/T.swift:10:5: error: cannot convert\n"
            }
            return nil
        }

        let builder = MutantBuilder(runner: runner)
        let summary = try builder.build(
            root: root.path(percentEncoded: false),
            plan: plan,
            flags: [],
            logURL: nil
        )
        #expect(summary.compiledCount == 7)
        #expect(summary.notCompiledCount == 2)
        #expect(summary.plan[1].compiles == false)
        #expect(summary.plan[7].compiles == false)
        for index in summary.plan.indices where index != 1 && index != 7 {
            #expect(summary.plan[index].compiles == true)
        }
    }

    @Test func parseErrorDiagnosticsStripsAnsiColoursAndHyperlinks() {
        let esc = "\u{001B}"
        let root = "/tmp/Repo"
        let known: Set<String> = [FindingTests.samplePath]
        let output = """
            \(esc)]8;;file:///tmp/Repo/\(FindingTests.samplePath)\(esc)\\\(esc)[1m/tmp/Repo/\(FindingTests.samplePath):7:9:\(esc)[0m\(esc)]8;;\(esc)\\ \(esc)[1;31merror:\(esc)[0m cannot assign to value
            `- \(esc)]8;;file:///private/tmp/Repo/\(FindingTests.samplePath)\(esc)\\/private/tmp/Repo/\(FindingTests.samplePath):12:5\(esc)]8;;\(esc)\\: \(esc)[31merror:\(esc)[0m missing return
            \(esc)[1m/tmp/Repo/\(FindingTests.samplePath):8:1:\(esc)[0m \(esc)[35mwarning:\(esc)[0m unused result
            """
        let diagnostics = MutantBuilder.parseErrorDiagnostics(
            output: output,
            root: root,
            knownPaths: known
        )
        #expect(
            diagnostics == [
                CompilerDiagnostic(relativePath: FindingTests.samplePath, line: 7),
                CompilerDiagnostic(relativePath: FindingTests.samplePath, line: 12),
            ]
        )
    }

    @Test func multilineStringOperandMutantStaysOutKeepsLinesAndMarksNotCompiled() throws {
        let path = "Sources/Sample/Multiline.swift"
        let source = #"""
            struct Multiline {
                func matches(_ text: String, _ flag: Bool) -> Bool {
                    let ok = (flag == true) && (text == """
                        hello
                        world
                        """)
                    return ok
                }
            }
            """#
        let plan = MutantFinder.findMutants(in: source, path: path)
        #expect(plan.count == 5)
        // #1: return, #2: flag == true, #3: true, #4: && (rhs holds multiline string), #5: text == """..."""
        let rewritten = MutantRewriter.rewrite(source: source, path: path, plan: plan)
        #expect(!Parser.parse(source: rewritten).hasError)

        let originalLines = source.split(separator: "\n", omittingEmptySubsequences: false).count
        let rewrittenLines = rewritten.split(separator: "\n", omittingEmptySubsequences: false).count
        #expect(rewrittenLines == originalLines)
        #expect(rewritten.contains("__fugueMutant == 1"))
        #expect(rewritten.contains("__fugueMutant == 2"))
        #expect(rewritten.contains("__fugueMutant == 3"))
        #expect(!rewritten.contains("__fugueMutant == 4"))
        #expect(!rewritten.contains("__fugueMutant == 5"))

        let stripped = MutantRewriter.stripSwitches(from: rewritten)
        #expect(Self.tokenStream(of: stripped) == Self.tokenStream(of: source))

        let root = try makeTempPackage(source: source, path: path)
        defer { try? FileManager.default.removeItem(at: root) }

        let runner = FakeBuildRunner(root: root, watchedPath: path) { _ in nil }
        let summary = try MutantBuilder(runner: runner).build(
            root: root.path(percentEncoded: false),
            plan: plan,
            flags: [],
            logURL: nil
        )
        #expect(summary.builds == 1)
        #expect(summary.compiledCount == 3)
        #expect(summary.notCompiledCount == 2)
        #expect(summary.plan[0].compiles == true)
        #expect(summary.plan[1].compiles == true)
        #expect(summary.plan[2].compiles == true)
        #expect(summary.plan[3].compiles == false)
        #expect(summary.plan[4].compiles == false)

        let onDisk = try String(contentsOf: root.appending(path: path), encoding: .utf8)
        let onDiskLines = onDisk.split(separator: "\n", omittingEmptySubsequences: false).count
        #expect(onDiskLines == originalLines)
        #expect(!onDisk.contains("__fugueMutant == 4"))
        #expect(!onDisk.contains("__fugueMutant == 5"))
    }

    @Test func buildKeepsThreeOfFourMutantsOnOneLineWhenOneIsGuilty() throws {
        let path = "Sources/Sample/SameLine.swift"
        let source = """
            func check(_ a: Int, _ b: Int, _ flag: Bool) -> Bool {
                return a >= 0 && b < 10 && flag
            }
            """
        let plan = MutantFinder.findMutants(in: source, path: path)
        #expect(plan.count == 4)
        #expect(plan.allSatisfy { $0.line == 2 })

        let root = try makeTempPackage(source: source, path: path)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootPath = root.path(percentEncoded: false)

        let runner = FakeBuildRunner(root: root, watchedPath: path) { content in
            if content.contains("__fugueMutant == 2") {
                return "\(rootPath)/\(path):2:19: error: simulated single-line failure\n"
            }
            return nil
        }

        let summary = try MutantBuilder(runner: runner).build(
            root: rootPath,
            plan: plan,
            flags: [],
            logURL: nil
        )
        #expect(summary.compiledCount == 3)
        #expect(summary.notCompiledCount == 1)
        #expect(summary.plan[0].compiles == true)
        #expect(summary.plan[1].compiles == false)
        #expect(summary.plan[2].compiles == true)
        #expect(summary.plan[3].compiles == true)
        #expect(summary.builds <= 6)
    }

    @Test func buildKeepsTwoOfFiveInitializerAssignmentsAndParallelizesTwoInitializers() throws {
        let onePath = "Sources/Sample/OneInit.swift"
        let oneSource = """
            struct First {
                let a: Int
                let b: Int
                let c: Int
                var d: Int = 0
                var e: Int = 0

                init() {
                    self.a = 1
                    self.b = 2
                    self.c = 3
                    self.d = 4
                    self.e = 5
                }
            }
            """
        let onePlan = MutantFinder.findMutants(in: oneSource, path: onePath)
        #expect(onePlan.count == 5)

        let oneRoot = try makeTempPackage(source: oneSource, path: onePath)
        defer { try? FileManager.default.removeItem(at: oneRoot) }
        let oneRootPath = oneRoot.path(percentEncoded: false)

        let oneRunner = FakeBuildRunner(root: oneRoot, watchedPath: onePath) { content in
            if content.contains("__fugueMutant != 1")
                || content.contains("__fugueMutant != 2")
                || content.contains("__fugueMutant != 3")
            {
                return "\(oneRootPath)/\(onePath):14:5: error: return from initializer without initializing all stored properties\n"
            }
            return nil
        }
        let oneSummary = try MutantBuilder(runner: oneRunner).build(
            root: oneRootPath,
            plan: onePlan,
            flags: [],
            logURL: nil
        )
        #expect(oneSummary.compiledCount == 2)
        #expect(oneSummary.notCompiledCount == 3)
        #expect(oneSummary.plan.map(\.compiles) == [false, false, false, true, true])
        #expect(oneSummary.builds == 7)

        let twoPath = "Sources/Sample/TwoInits.swift"
        let twoSource = """
            struct Pair {
                let a: Int
                let b: Int
                let c: Int
                var d: Int = 0
                var e: Int = 0

                init(first: Int) {
                    self.a = 1
                    self.b = 2
                    self.c = 3
                    self.d = 4
                    self.e = 5
                }

                init(second: Int) {
                    self.a = 1
                    self.b = 2
                    self.c = 3
                    self.d = 4
                    self.e = 5
                }
            }
            """
        let twoPlan = MutantFinder.findMutants(in: twoSource, path: twoPath)
        #expect(twoPlan.count == 10)

        let twoRoot = try makeTempPackage(source: twoSource, path: twoPath)
        defer { try? FileManager.default.removeItem(at: twoRoot) }
        let twoRootPath = twoRoot.path(percentEncoded: false)

        let twoRunner = FakeBuildRunner(root: twoRoot, watchedPath: twoPath) { content in
            var errors = ""
            if Self.holdsSwitch(ofSkipped: 1, in: content)
                || Self.holdsSwitch(ofSkipped: 2, in: content)
                || Self.holdsSwitch(ofSkipped: 3, in: content)
            {
                errors += "\(twoRootPath)/\(twoPath):14:5: error: uninitialized stored properties\n"
            }
            if Self.holdsSwitch(ofSkipped: 6, in: content)
                || Self.holdsSwitch(ofSkipped: 7, in: content)
                || Self.holdsSwitch(ofSkipped: 8, in: content)
            {
                errors += "\(twoRootPath)/\(twoPath):22:5: error: uninitialized stored properties\n"
            }
            return errors.isEmpty ? nil : errors
        }
        let twoSummary = try MutantBuilder(runner: twoRunner).build(
            root: twoRootPath,
            plan: twoPlan,
            flags: [],
            logURL: nil
        )
        #expect(twoSummary.compiledCount == 4)
        #expect(twoSummary.notCompiledCount == 6)
        #expect(
            twoSummary.plan.map(\.compiles)
                == [false, false, false, true, true, false, false, false, true, true]
        )
        #expect(twoSummary.builds <= oneSummary.builds)
    }

    @Test func buildKeepsLongSkipWhenInnerMutantIsRejected() throws {
        let path = "Sources/Sample/LongSkip.swift"
        let source = """
            func work(_ x: Int) {
                record(
                    x,
                    x + 1
                )
            }
            func record(_ a: Int, _ b: Int) {}
            """
        let plan = MutantFinder.findMutants(in: source, path: path)
        #expect(plan.count == 2)
        #expect(plan[0].kind == .skip)
        #expect(plan[1].kind == .one)

        let root = try makeTempPackage(source: source, path: path)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootPath = root.path(percentEncoded: false)

        let runner = FakeBuildRunner(root: root, watchedPath: path) { content in
            if content.contains("__fugueMutant == 2") {
                return "\(rootPath)/\(path):4:11: error: cannot convert inner mutant\n"
            }
            return nil
        }

        let summary = try MutantBuilder(runner: runner).build(
            root: rootPath,
            plan: plan,
            flags: [],
            logURL: nil
        )
        #expect(summary.compiledCount == 1)
        #expect(summary.notCompiledCount == 1)
        #expect(summary.plan[0].compiles == true)
        #expect(summary.plan[1].compiles == false)
    }

    @Test func buildDoesNotCondemnTwoSuspectsOnSharedAmbiguousRoundError() throws {
        let path = "Sources/Sample/Ambiguous.swift"
        let source = """
            struct Ambiguous {
                var first = 0
                var second = 0
                init() {
                    first = 1
                    second = 2
                }
            }
            """
        let plan = MutantFinder.findMutants(in: source, path: path)
        #expect(plan.count == 2)

        let root = try makeTempPackage(source: source, path: path)
        defer { try? FileManager.default.removeItem(at: root) }
        let rootPath = root.path(percentEncoded: false)

        final class CounterBox: Sendable {
            private let storage = Mutex<Int>(0)
            func next() -> Int {
                storage.withLock { value in
                    value += 1
                    return value
                }
            }
        }

        let seenBothCount = CounterBox()
        let runner = FakeBuildRunner(root: root, watchedPath: path) { content in
            let has1 = content.contains("__fugueMutant != 1")
            let has2 = content.contains("__fugueMutant != 2")
            if has1 && has2 {
                let count = seenBothCount.next()
                if count == 1 {
                    // First build maps each mutant to its own line so both enter the same first round.
                    return """
                        \(rootPath)/\(path):5:9: error: line error one
                        \(rootPath)/\(path):6:9: error: line error two
                        """
                }
                // Round 1 sees a shared scope error at the closing brace that could be either mutant.
                return "\(rootPath)/\(path):7:5: error: shared scope error\n"
            }
            if has2 {
                return "\(rootPath)/\(path):7:5: error: guilty second mutant\n"
            }
            return nil
        }

        let summary = try MutantBuilder(runner: runner).build(
            root: rootPath,
            plan: plan,
            flags: [],
            logURL: nil
        )
        #expect(summary.compiledCount == 1)
        #expect(summary.notCompiledCount == 1)
        #expect(summary.plan[0].compiles == true)
        #expect(summary.plan[1].compiles == false)
    }
}
