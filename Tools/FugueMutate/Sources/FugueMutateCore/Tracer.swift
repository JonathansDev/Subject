import Foundation

/// Runs each test of `<Module>Tests` on its own with every mutant off and collects
/// per-test line coverage from `llvm-cov export`, elapsed duration, and usability.
public struct MutantTracer: Sendable {
    private let runner: any ProcessRunning
    private let swiftExecutable: String
    private let xcrunExecutable: String
    private let testBinaryOverride: String?
    private let testTimeoutSeconds: Double

    public init(
        runner: any ProcessRunning,
        swiftExecutable: String = "/usr/bin/swift",
        xcrunExecutable: String = "/usr/bin/xcrun",
        testBinaryOverride: String? = nil,
        testTimeoutSeconds: Double = 600
    ) {
        self.runner = runner
        self.swiftExecutable = swiftExecutable
        self.xcrunExecutable = xcrunExecutable
        self.testBinaryOverride = testBinaryOverride
        self.testTimeoutSeconds = testTimeoutSeconds
    }

    public func trace(
        root: String,
        module: String,
        logURL: URL?
    ) throws -> [TraceEntry] {
        let rootURL = URL(filePath: root).standardizedFileURL
        let rootPath = rootURL.path(percentEncoded: false)
        let testBinary = try resolveTestBinary(rootPath: rootPath, logURL: logURL)
        let tests = try listTests(rootPath: rootPath, module: module, logURL: logURL)

        var entries: [TraceEntry] = []
        entries.reserveCapacity(tests.count)

        for testID in tests {
            let entry = try traceSingleTest(
                testID: testID,
                rootPath: rootPath,
                module: module,
                testBinary: testBinary,
                logURL: logURL
            )
            entries.append(entry)
        }
        return entries
    }

    private func listTests(rootPath: String, module: String, logURL: URL?) throws -> [String] {
        let outcome = try runner.run(
            ProcessRequest(
                executable: swiftExecutable,
                arguments: ["test", "list", "--skip-build", "--disable-xctest"],
                workingDirectory: rootPath,
                environmentOverrides: [
                    "FUGUE_MUTANT": nil,
                    "FUGUE_TIER": "push",
                ]
            )
        )
        appendLog("== swift test list (exit \(outcome.exitCode))\n\(outcome.output)\n", to: logURL)
        guard outcome.exitCode == 0 else {
            throw MutateToolError(
                publicMessage: "Could not list the module's tests.",
                detailMessage: "swift test list failed with exit \(outcome.exitCode)"
            )
        }
        return TestOutputParser.parseTestList(outcome.output, module: module)
    }

    private func resolveTestBinary(rootPath: String, logURL: URL?) throws -> String {
        if let testBinaryOverride {
            return testBinaryOverride
        }
        let outcome = try runner.run(
            ProcessRequest(
                executable: swiftExecutable,
                arguments: ["build", "--show-bin-path"],
                workingDirectory: rootPath
            )
        )
        appendLog("== swift build --show-bin-path (exit \(outcome.exitCode))\n\(outcome.output)\n", to: logURL)
        guard outcome.exitCode == 0 else {
            throw MutateToolError(
                publicMessage: "Could not locate the test build directory.",
                detailMessage: "swift build --show-bin-path failed with exit \(outcome.exitCode)"
            )
        }
        let binPath = outcome.output
            .split(whereSeparator: \.isNewline)
            .last
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let binURL = URL(filePath: binPath)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: binURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            throw MutateToolError(
                publicMessage: "Could not read the test build directory.",
                detailMessage: "Cannot list contents of \(binPath)"
            )
        }
        for item in contents.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if item.pathExtension == "xctest" {
                let stem = item.deletingPathExtension().lastPathComponent
                let candidate = item
                    .appending(path: "Contents")
                    .appending(path: "MacOS")
                    .appending(path: stem)
                if FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
                    return candidate.path(percentEncoded: false)
                }
            }
        }
        throw MutateToolError(
            publicMessage: "Could not locate the built test binary.",
            detailMessage: "No .xctest bundle executable found in \(binPath)"
        )
    }

    private func traceSingleTest(
        testID: String,
        rootPath: String,
        module: String,
        testBinary: String,
        logURL: URL?
    ) throws -> TraceEntry {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "fugue-mutate-trace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let profrawPattern = tempDir.appending(path: "prof-%p.profraw").path(percentEncoded: false)
        let pattern = TestOutputParser.filterPattern(for: testID)
        let outcome = try runner.run(
            ProcessRequest(
                executable: swiftExecutable,
                arguments: [
                    "test", "--skip-build", "--ignore-lock", "--disable-xctest",
                    "--filter", pattern,
                ],
                workingDirectory: rootPath,
                environmentOverrides: [
                    "FUGUE_MUTANT": nil,
                    "FUGUE_TIER": "push",
                    "LLVM_PROFILE_FILE": profrawPattern,
                ],
                timeoutSeconds: testTimeoutSeconds,
                isolateProcessGroup: true
            )
        )
        appendLog("== Trace \(testID) (exit \(outcome.exitCode))\n\(outcome.output)\n", to: logURL)

        let classification = TestOutputParser.classifyTestOutput(outcome.output, testID: testID)
        if !outcome.timedOut && !outcome.terminatedBySignal {
            if outcome.exitCode == 0 {
                if !classification.matched {
                    throw MutateToolError(
                        publicMessage: "A test filter matched no test.",
                        detailMessage: "Trace filter for \(testID) exited 0 without starting or skipping the test."
                    )
                }
            } else if !classification.started && !classification.crashed {
                throw MutateToolError(
                    publicMessage: "The test runner failed before starting a test.",
                    detailMessage: "Trace for \(testID) exited \(outcome.exitCode) without starting or crashing the test."
                )
            }
        }

        let passed = outcome.exitCode == 0
            && !outcome.timedOut
            && !outcome.terminatedBySignal
            && !classification.skipped
        let usable = passed && !classification.knownIssue

        let profrawFiles = ((try? FileManager.default.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: nil
        )) ?? [])
            .filter { $0.pathExtension == "profraw" }
            .map { $0.path(percentEncoded: false) }
            .sorted()

        var coveredLines: [String: [Int]] = [:]
        if !profrawFiles.isEmpty {
            let profdataPath = tempDir.appending(path: "merged.profdata").path(percentEncoded: false)
            let mergeOutcome = try runner.run(
                ProcessRequest(
                    executable: xcrunExecutable,
                    arguments: ["llvm-profdata", "merge", "-sparse"] + profrawFiles + ["-o", profdataPath],
                    workingDirectory: rootPath
                )
            )
            appendLog("== llvm-profdata merge \(testID) (exit \(mergeOutcome.exitCode))\n\(mergeOutcome.output)\n", to: logURL)
            guard mergeOutcome.exitCode == 0 else {
                throw MutateToolError(
                    publicMessage: "Could not merge coverage profile data.",
                    detailMessage: "llvm-profdata merge failed for \(testID): \(mergeOutcome.output)"
                )
            }

            let moduleSourcesPath = URL(filePath: rootPath)
                .appending(path: "Sources")
                .appending(path: module)
                .path(percentEncoded: false)
            let exportOutcome = try runner.run(
                ProcessRequest(
                    executable: xcrunExecutable,
                    arguments: [
                        "llvm-cov", "export",
                        "-format=text",
                        "-instr-profile=\(profdataPath)",
                        testBinary,
                        "--",
                        moduleSourcesPath,
                    ],
                    workingDirectory: rootPath
                )
            )
            guard exportOutcome.exitCode == 0 else {
                appendLog("== llvm-cov export \(testID) (exit \(exportOutcome.exitCode))\n\(exportOutcome.output)\n", to: logURL)
                throw MutateToolError(
                    publicMessage: "Could not export coverage data.",
                    detailMessage: "llvm-cov export failed for \(testID): \(exportOutcome.output)"
                )
            }
            coveredLines = try CoverageReader.coveredLines(
                from: exportOutcome.output,
                root: rootPath,
                module: module
            )
        }

        return TraceEntry(
            test: testID,
            passed: passed,
            knownIssue: classification.knownIssue,
            usable: usable,
            seconds: outcome.seconds,
            lines: coveredLines
        )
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
