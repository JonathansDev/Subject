import Foundation

public struct CLIOutput: Sendable, Equatable {
    public let stdout: String
    public let stderr: String
    public let exitCode: Int32

    public init(stdout: String = "", stderr: String = "", exitCode: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

/// Command-line entry point for `FugueMutate`.
/// Every line emitted to `stdout` or `stderr` is guaranteed to contain only fixed English
/// sentences and numbers — never paths, file/module/function/test names, or compiler output.
public enum FugueMutateCLI {
    public static func run(
        arguments: [String],
        runner: any ProcessRunning = SystemProcessRunner()
    ) -> CLIOutput {
        guard let command = arguments.first else {
            return CLIOutput(stderr: "Missing subcommand.\n", exitCode: 2)
        }
        let rest = Array(arguments.dropFirst())
        let logURL = extractLogURL(from: rest)
        do {
            let line: String
            switch command {
            case "plan":
                line = try runPlan(rest)
            case "build":
                line = try runBuild(rest, runner: runner, logURL: logURL)
            case "trace":
                line = try runTrace(rest, runner: runner, logURL: logURL)
            case "run":
                line = try runMutants(rest, runner: runner, logURL: logURL)
            default:
                throw MutateToolError(
                    publicMessage: "Unknown subcommand.",
                    detailMessage: "Unknown subcommand: \(command)"
                )
            }
            return CLIOutput(stdout: line + "\n", exitCode: 0)
        } catch let error as MutateToolError {
            writeDetailLog("Error: \(error.detailMessage)\n", to: logURL)
            return CLIOutput(stderr: error.publicMessage + "\n", exitCode: 2)
        } catch {
            writeDetailLog("Unexpected error: \(error)\n", to: logURL)
            return CLIOutput(stderr: "The mutation tool encountered an unexpected error.\n", exitCode: 2)
        }
    }

    private static func runPlan(_ args: [String]) throws -> String {
        let parsed = try ParsedOptions.parse(
            args,
            single: ["--root", "--module", "--out"],
            repeated: []
        )
        let root = try parsed.required("--root")
        let module = try parsed.required("--module")
        let out = try parsed.required("--out")

        let mutants = try MutantPlanner.plan(root: root, module: module)
        let encoded = try JSONLines.encode(mutants)
        try writeOutput(encoded, to: out)
        return "Planned \(mutants.count) mutants."
    }

    private static func runBuild(
        _ args: [String],
        runner: any ProcessRunning,
        logURL: URL?
    ) throws -> String {
        let parsed = try ParsedOptions.parse(
            args,
            single: ["--root", "--plan", "--out"],
            repeated: ["--flag"]
        )
        let root = try parsed.required("--root")
        let planPath = try parsed.required("--plan")
        let out = try parsed.required("--out")
        let flags = parsed.repeated["--flag"] ?? []

        let planText = try readInput(planPath, description: "plan")
        let plan: [PlannedMutant]
        do {
            plan = try JSONLines.decode(PlannedMutant.self, from: planText)
        } catch {
            throw MutateToolError(
                publicMessage: "Could not decode the plan file.",
                detailMessage: "Plan decode failed: \(error)"
            )
        }

        let builder = MutantBuilder(runner: runner)
        let summary = try builder.build(root: root, plan: plan, flags: flags, logURL: logURL)
        let encoded = try JSONLines.encode(summary.plan)
        try writeOutput(encoded, to: out)
        return "Built \(summary.compiledCount) of \(summary.plan.count) mutants (\(summary.notCompiledCount) did not compile, \(summary.builds) builds)."
    }

    private static func runTrace(
        _ args: [String],
        runner: any ProcessRunning,
        logURL: URL?
    ) throws -> String {
        let parsed = try ParsedOptions.parse(
            args,
            single: ["--root", "--module", "--out"],
            repeated: []
        )
        let root = try parsed.required("--root")
        let module = try parsed.required("--module")
        let out = try parsed.required("--out")

        let tracer = MutantTracer(runner: runner)
        let entries = try tracer.trace(root: root, module: module, logURL: logURL)
        let encoded = try JSONLines.encode(entries)
        try writeOutput(encoded, to: out)
        let usable = entries.filter(\.usable).count
        let skipped = entries.count - usable
        return "Traced \(entries.count) tests (\(usable) usable, \(skipped) skipped)."
    }

    private static func runMutants(
        _ args: [String],
        runner: any ProcessRunning,
        logURL: URL?
    ) throws -> String {
        let parsed = try ParsedOptions.parse(
            args,
            single: ["--root", "--plan", "--trace", "--generation", "--out", "--share", "--minutes"],
            repeated: ["--previous"]
        )
        let root = try parsed.required("--root")
        let planPath = try parsed.required("--plan")
        let tracePath = try parsed.required("--trace")
        let generation = try parsed.required("--generation")
        let out = try parsed.required("--out")
        let share: MutantShare
        if let rawShare = parsed.optional("--share") {
            share = try MutantShare.parse(rawShare)
        } else {
            share = try MutantShare(index: 1, total: 1)
        }
        let minutes: Int?
        if let rawMinutes = parsed.optional("--minutes") {
            guard let parsedMinutes = Int(rawMinutes), parsedMinutes >= 0 else {
                throw MutateToolError(
                    publicMessage: "Invalid minutes value.",
                    detailMessage: "Invalid --minutes value: \(rawMinutes)"
                )
            }
            minutes = parsedMinutes
        } else {
            minutes = nil
        }

        let plan: [PlannedMutant]
        do {
            plan = try JSONLines.decode(PlannedMutant.self, from: try readInput(planPath, description: "plan"))
        } catch let error as MutateToolError {
            throw error
        } catch {
            throw MutateToolError(
                publicMessage: "Could not decode the plan file.",
                detailMessage: "Plan decode failed: \(error)"
            )
        }

        let trace: [TraceEntry]
        do {
            trace = try JSONLines.decode(TraceEntry.self, from: try readInput(tracePath, description: "trace"))
        } catch let error as MutateToolError {
            throw error
        } catch {
            throw MutateToolError(
                publicMessage: "Could not decode the trace file.",
                detailMessage: "Trace decode failed: \(error)"
            )
        }

        var previous: [MutantResult] = []
        for previousPath in parsed.repeated["--previous"] ?? [] {
            let text = try readInput(previousPath, description: "previous results")
            do {
                previous.append(contentsOf: try JSONLines.decode(MutantResult.self, from: text))
            } catch {
                throw MutateToolError(
                    publicMessage: "Could not decode a previous results file.",
                    detailMessage: "Previous results decode failed for \(previousPath): \(error)"
                )
            }
        }

        let mutantRunner = MutantRunner(runner: runner)
        let summary = try mutantRunner.run(
            root: root,
            plan: plan,
            trace: trace,
            generation: generation,
            share: share,
            minutes: minutes,
            previousResults: previous,
            outputURL: URL(filePath: out),
            logURL: logURL
        )
        return "Ran \(summary.results.count) mutants: \(summary.caught) caught, \(summary.survived) survived, \(summary.notCompiled) did not compile, \(summary.notRun) not run (\(summary.reused) reused)."
    }

    private static func extractLogURL(from args: [String]) -> URL? {
        var index = 0
        while index + 1 < args.count {
            if args[index] == "--out" {
                return URL(filePath: args[index + 1] + ".log")
            }
            index += 1
        }
        return nil
    }

    private static func readInput(_ path: String, description: String) throws -> String {
        do {
            return try String(contentsOf: URL(filePath: path), encoding: .utf8)
        } catch {
            throw MutateToolError(
                publicMessage: "Could not read an input file.",
                detailMessage: "Failed to read \(description) at \(path): \(error)"
            )
        }
    }

    private static func writeOutput(_ text: String, to path: String) throws {
        let url = URL(filePath: path)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw MutateToolError(
                publicMessage: "Could not write the output file.",
                detailMessage: "Failed to write \(path): \(error)"
            )
        }
    }

    private static func writeDetailLog(_ text: String, to logURL: URL?) {
        guard let logURL else { return }
        let dir = logURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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

private struct ParsedOptions {
    let single: [String: String]
    let repeated: [String: [String]]

    static func parse(
        _ args: [String],
        single singleNames: Set<String>,
        repeated repeatedNames: Set<String>
    ) throws -> ParsedOptions {
        var single: [String: String] = [:]
        var repeated: [String: [String]] = [:]
        var index = 0
        while index < args.count {
            let token = args[index]
            if singleNames.contains(token) {
                guard index + 1 < args.count else {
                    throw MutateToolError(
                        publicMessage: "Missing option value.",
                        detailMessage: "Missing value for \(token)"
                    )
                }
                single[token] = args[index + 1]
                index += 2
            } else if repeatedNames.contains(token) {
                guard index + 1 < args.count else {
                    throw MutateToolError(
                        publicMessage: "Missing option value.",
                        detailMessage: "Missing value for \(token)"
                    )
                }
                repeated[token, default: []].append(args[index + 1])
                index += 2
            } else {
                throw MutateToolError(
                    publicMessage: "Unexpected command-line argument.",
                    detailMessage: "Unexpected argument: \(token)"
                )
            }
        }
        return ParsedOptions(single: single, repeated: repeated)
    }

    func required(_ name: String) throws -> String {
        guard let value = single[name], !value.isEmpty else {
            throw MutateToolError(
                publicMessage: "Missing required option.",
                detailMessage: "Missing required option \(name)"
            )
        }
        return value
    }

    func optional(_ name: String) -> String? {
        single[name]
    }
}
