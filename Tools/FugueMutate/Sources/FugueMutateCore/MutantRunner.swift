import Foundation

public struct MutantShare: Sendable, Equatable {
    public let index: Int
    public let total: Int

    public init(index: Int, total: Int) throws {
        guard total >= 1, index >= 1, index <= total else {
            throw MutateToolError(
                publicMessage: "Invalid share specification.",
                detailMessage: "Invalid share \(index)/\(total)"
            )
        }
        self.index = index
        self.total = total
    }

    public static func parse(_ raw: String) throws -> MutantShare {
        let parts = raw.split(separator: "/")
        guard parts.count == 2, let i = Int(parts[0]), let n = Int(parts[1]) else {
            throw MutateToolError(
                publicMessage: "Invalid share specification.",
                detailMessage: "Expected <i>/<n>, got \(raw)"
            )
        }
        return try MutantShare(index: i, total: n)
    }

    /// True when the mutant at 0-based `planIndex` belongs to this share.
    public func includes(planIndex: Int) -> Bool {
        planIndex % total == index - 1
    }
}

public struct RunSummary: Sendable, Equatable {
    public let results: [MutantResult]
    public let caught: Int
    public let survived: Int
    public let notCompiled: Int
    public let notRun: Int
    public let reused: Int
}

/// Runs the planned mutants assigned to a share, streaming each result line to disk immediately,
/// reusing unchanged results from `--previous`, ordering covering tests by catch count, and
/// stopping cleanly once `--minutes` elapses.
public struct MutantRunner: Sendable {
    private let runner: any ProcessRunning
    private let swiftExecutable: String
    private let elapsedSecondsProvider: @Sendable () -> Double

    public init(
        runner: any ProcessRunning,
        swiftExecutable: String = "/usr/bin/swift",
        elapsedSecondsProvider: (@Sendable () -> Double)? = nil
    ) {
        self.runner = runner
        self.swiftExecutable = swiftExecutable
        if let elapsedSecondsProvider {
            self.elapsedSecondsProvider = elapsedSecondsProvider
        } else {
            let clock = ContinuousClock()
            let start = clock.now
            self.elapsedSecondsProvider = {
                let duration = start.duration(to: clock.now)
                return Double(duration.components.seconds)
                    + Double(duration.components.attoseconds) / 1e18
            }
        }
    }

    private struct CacheKey: Hashable {
        let id: String
        let key: String
    }

    public func run(
        root: String,
        plan: [PlannedMutant],
        trace: [TraceEntry],
        generation: String,
        share: MutantShare,
        minutes: Int?,
        previousResults: [MutantResult],
        outputURL: URL?,
        logURL: URL?
    ) throws -> RunSummary {
        let rootURL = URL(filePath: root).standardizedFileURL
        let rootPath = rootURL.path(percentEncoded: false)

        let module = inferModule(plan: plan, trace: trace)
        let testIndex = try module.map { try TestTargetIndex.load(root: rootPath, module: $0) }
            ?? TestTargetIndex(
                fileContents: [:],
                helperFiles: [],
                filesByQualifiedTest: [:],
                filesByFunctionName: [:]
            )

        // Index previous reusable results for the same generation.
        var previousMap: [CacheKey: MutantResult] = [:]
        for item in previousResults where item.generation == generation {
            if item.result == .caught || item.result == .survived {
                previousMap[CacheKey(id: item.id, key: item.key)] = item
            }
        }

        // Index trace coverage by (path, line).
        var entriesByPathAndLine: [String: [Int: [TraceEntry]]] = [:]
        for entry in trace {
            for (path, lines) in entry.lines {
                for line in lines {
                    entriesByPathAndLine[path, default: [:]][line, default: []].append(entry)
                }
            }
        }

        // Precompute switch-stripped enclosing function texts for every file referenced in our share.
        let shareMutants = plan.enumerated().compactMap { index, mutant -> PlannedMutant? in
            share.includes(planIndex: index) ? mutant : nil
        }
        var functionTextsByPath: [String: [String: String]] = [:]
        for path in Set(shareMutants.map(\.path)).sorted() {
            let fileURL = rootURL.appending(path: path)
            let rawSource: String
            do {
                rawSource = try String(contentsOf: fileURL, encoding: .utf8)
            } catch {
                throw MutateToolError(
                    publicMessage: "Could not read a source file for cache hashing.",
                    detailMessage: "Failed to read \(path): \(error)"
                )
            }
            let cleanSource = MutantRewriter.stripSwitches(from: rawSource)
            functionTextsByPath[path] = MutantFinder.enclosingFunctionTexts(in: cleanSource, path: path)
        }

        // Prepare streaming output file so partial results survive an interrupted run.
        let outputHandle: FileHandle?
        if let outputURL {
            let parentDir = outputURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            _ = FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil)
            outputHandle = try FileHandle(forWritingTo: outputURL)
        } else {
            outputHandle = nil
        }
        defer { try? outputHandle?.close() }

        var results: [MutantResult] = []
        results.reserveCapacity(shareMutants.count)
        var catchCounts: [String: Int] = [:]
        var caughtCount = 0
        var survivedCount = 0
        var notCompiledCount = 0
        var notRunCount = 0
        var reusedCount = 0

        func emit(_ result: MutantResult) throws {
            results.append(result)
            if let outputHandle {
                let line = try JSONLines.encodeLine(result)
                try outputHandle.write(contentsOf: Data(line.utf8))
            }
            switch result.result {
            case .caught: caughtCount += 1
            case .survived: survivedCount += 1
            case .notCompiled: notCompiledCount += 1
            case .notRun: notRunCount += 1
            }
        }

        let budgetSeconds = minutes.map { Double($0) * 60.0 }

        for mutant in shareMutants {
            let covering = (entriesByPathAndLine[mutant.path]?[mutant.line] ?? [])
                .sorted { $0.test < $1.test }
            let testIDs = covering.map(\.test)
            let funcTexts = functionTextsByPath[mutant.path] ?? [:]
            let enclosingText = funcTexts[mutant.function] ?? funcTexts["file"] ?? ""
            let cacheKey = testIndex.cacheKey(functionText: enclosingText, testIDs: testIDs)

            if mutant.compiles == false {
                try emit(
                    MutantResult(
                        mutant: mutant,
                        generation: generation,
                        result: .notCompiled,
                        tests: testIDs,
                        seconds: 0,
                        key: cacheKey
                    )
                )
                continue
            }

            if let previous = previousMap[CacheKey(id: mutant.id, key: cacheKey)] {
                reusedCount += 1
                try emit(
                    MutantResult(
                        mutant: mutant,
                        generation: generation,
                        result: previous.result,
                        tests: testIDs,
                        caughtBy: previous.caughtBy,
                        timedOut: previous.timedOut,
                        seconds: previous.seconds,
                        key: cacheKey
                    )
                )
                continue
            }

            if let budgetSeconds, elapsedSecondsProvider() >= budgetSeconds {
                try emit(
                    MutantResult(
                        mutant: mutant,
                        generation: generation,
                        result: .notRun,
                        tests: testIDs,
                        seconds: 0,
                        key: cacheKey
                    )
                )
                continue
            }

            let usable = covering.filter(\.usable).sorted { lhs, rhs in
                let lhsCatches = catchCounts[lhs.test, default: 0]
                let rhsCatches = catchCounts[rhs.test, default: 0]
                if lhsCatches != rhsCatches {
                    return lhsCatches > rhsCatches
                }
                if lhs.seconds != rhs.seconds {
                    return lhs.seconds < rhs.seconds
                }
                return lhs.test < rhs.test
            }

            if usable.isEmpty {
                try emit(
                    MutantResult(
                        mutant: mutant,
                        generation: generation,
                        result: .survived,
                        tests: testIDs,
                        seconds: 0,
                        key: cacheKey
                    )
                )
                continue
            }

            var caughtBy: String?
            var timedOut: Bool?
            var elapsedForMutant = 0.0

            for entry in usable {
                let timeout = max(30.0, 3.0 * entry.seconds)
                let pattern = TestOutputParser.filterPattern(for: entry.test)
                let outcome = try runner.run(
                    ProcessRequest(
                        executable: swiftExecutable,
                        arguments: [
                            "test", "--skip-build", "--ignore-lock", "--disable-xctest",
                            "--filter", pattern,
                        ],
                        workingDirectory: rootPath,
                        environmentOverrides: [
                            "FUGUE_MUTANT": String(mutant.number),
                            "FUGUE_TIER": "push",
                            "LLVM_PROFILE_FILE": "/dev/null",
                        ],
                        timeoutSeconds: timeout,
                        isolateProcessGroup: true
                    )
                )
                elapsedForMutant += outcome.seconds
                appendLog(
                    "== Mutant #\(mutant.number) (\(mutant.id)) test \(entry.test) (exit \(outcome.exitCode), timeout \(outcome.timedOut), signal \(outcome.terminatedBySignal))\n",
                    to: logURL
                )

                if outcome.timedOut {
                    caughtBy = entry.test
                    timedOut = true
                    catchCounts[entry.test, default: 0] += 1
                    break
                }
                if outcome.terminatedBySignal {
                    caughtBy = entry.test
                    timedOut = nil
                    catchCounts[entry.test, default: 0] += 1
                    break
                }

                let classification = TestOutputParser.classifyTestOutput(outcome.output, testID: entry.test)
                if outcome.exitCode != 0 {
                    if classification.started || classification.crashed {
                        caughtBy = entry.test
                        timedOut = nil
                        catchCounts[entry.test, default: 0] += 1
                        break
                    }
                    appendLog(outcome.output + "\n", to: logURL)
                    throw MutateToolError(
                        publicMessage: "The test runner failed before starting a test.",
                        detailMessage: "Run for \(entry.test) on mutant \(mutant.id) exited \(outcome.exitCode) without starting or crashing the test."
                    )
                }

                if !classification.matched {
                    appendLog(outcome.output + "\n", to: logURL)
                    throw MutateToolError(
                        publicMessage: "A test filter matched no test.",
                        detailMessage: "Run filter for \(entry.test) on mutant \(mutant.id) matched no test."
                    )
                }
            }

            try emit(
                MutantResult(
                    mutant: mutant,
                    generation: generation,
                    result: caughtBy != nil ? .caught : .survived,
                    tests: testIDs,
                    caughtBy: caughtBy,
                    timedOut: timedOut,
                    seconds: elapsedForMutant,
                    key: cacheKey
                )
            )
        }

        return RunSummary(
            results: results,
            caught: caughtCount,
            survived: survivedCount,
            notCompiled: notCompiledCount,
            notRun: notRunCount,
            reused: reusedCount
        )
    }

    private func inferModule(plan: [PlannedMutant], trace: [TraceEntry]) -> String? {
        for mutant in plan {
            let parts = mutant.path.split(separator: "/")
            if parts.count >= 2 && parts[0] == "Sources" {
                return String(parts[1])
            }
        }
        for entry in trace {
            if let dot = entry.test.firstIndex(of: ".") {
                let target = String(entry.test[..<dot])
                if target.hasSuffix("Tests") {
                    return String(target.dropLast("Tests".count))
                }
            }
        }
        return nil
    }

    private func appendLog(_ text: String, to logURL: URL?) {
        guard let logURL else { return }
        let path = logURL.path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: path) {
            _ = FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
