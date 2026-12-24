import Foundation

public struct ProcessRequest: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    public let workingDirectory: String
    /// Environment overrides applied on top of the current process environment.
    /// A `nil` value removes the variable from the child environment.
    public let environmentOverrides: [String: String?]
    public let timeoutSeconds: Double?
    public let isolateProcessGroup: Bool

    public init(
        executable: String,
        arguments: [String],
        workingDirectory: String,
        environmentOverrides: [String: String?] = [:],
        timeoutSeconds: Double? = nil,
        isolateProcessGroup: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environmentOverrides = environmentOverrides
        self.timeoutSeconds = timeoutSeconds
        self.isolateProcessGroup = isolateProcessGroup
    }
}

public struct ProcessOutcome: Sendable, Equatable {
    public let exitCode: Int32
    public let terminatedBySignal: Bool
    public let timedOut: Bool
    public let output: String
    public let seconds: Double

    public init(
        exitCode: Int32,
        terminatedBySignal: Bool = false,
        timedOut: Bool = false,
        output: String,
        seconds: Double
    ) {
        self.exitCode = exitCode
        self.terminatedBySignal = terminatedBySignal
        self.timedOut = timedOut
        self.output = output
        self.seconds = seconds
    }
}

public protocol ProcessRunning: Sendable {
    func run(_ request: ProcessRequest) throws -> ProcessOutcome
}

/// Runs subprocesses via `Foundation.Process`, redirecting combined output to a temporary file
/// (preventing pipe deadlocks and avoiding any mutable closure captures under Swift 6).
/// When `isolateProcessGroup` or `timeoutSeconds` is set, launches through `/usr/bin/perl`
/// with `setpgrp(0, 0)` so a timeout kills the child and every process it spawned.
public struct SystemProcessRunner: ProcessRunning {
    private static let perlGroupScript = """
        use strict;
        use warnings;
        my ($seconds, $status_file, @cmd) = @ARGV;
        my $child = fork();
        if (!defined $child) { exit 127; }
        if ($child == 0) {
            setpgrp(0, 0);
            exec @cmd;
            exit 127;
        }
        my $timed_out = 0;
        $SIG{ALRM} = sub {
            $timed_out = 1;
            kill "KILL", -$child;
        };
        $SIG{TERM} = sub {
            kill "KILL", -$child;
            waitpid($child, 0);
            exit 143;
        };
        alarm($seconds) if $seconds > 0;
        waitpid($child, 0);
        my $raw = $?;
        alarm(0);
        my $sig = $raw & 127;
        my $code = $raw >> 8;
        if (open my $fh, ">", $status_file) {
            if ($timed_out) {
                print $fh "timeout";
            } elsif ($sig) {
                print $fh "signal:$sig";
            } else {
                print $fh "exit:$code";
            }
            close $fh;
        }
        exit($timed_out ? 124 : ($sig ? 128 + $sig : $code));
        """

    public init() {}

    public func run(_ request: ProcessRequest) throws -> ProcessOutcome {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "fugue-mutate-proc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outputURL = tempDir.appending(path: "output.txt")
        let statusURL = tempDir.appending(path: "status.txt")
        _ = FileManager.default.createFile(atPath: outputURL.path(percentEncoded: false), contents: nil)
        let outputHandle = try FileHandle(forWritingTo: outputURL)

        let process = Process()
        process.currentDirectoryURL = URL(filePath: request.workingDirectory)
        var env = ProcessInfo.processInfo.environment
        for (key, value) in request.environmentOverrides {
            if let value {
                env[key] = value
            } else {
                env.removeValue(forKey: key)
            }
        }
        process.environment = env
        process.standardOutput = outputHandle
        process.standardError = outputHandle

        let usesWrapper = request.isolateProcessGroup || request.timeoutSeconds != nil
        if usesWrapper {
            let timeoutInt: Int
            if let timeoutSeconds = request.timeoutSeconds {
                timeoutInt = max(1, Int(ceil(timeoutSeconds)))
            } else {
                timeoutInt = 0
            }
            process.executableURL = URL(filePath: "/usr/bin/perl")
            process.arguments = [
                "-e", Self.perlGroupScript,
                String(timeoutInt),
                statusURL.path(percentEncoded: false),
                request.executable,
            ] + request.arguments
        } else {
            process.executableURL = URL(filePath: request.executable)
            process.arguments = request.arguments
        }

        let clock = ContinuousClock()
        let start = clock.now
        do {
            try process.run()
        } catch {
            try? outputHandle.close()
            throw MutateToolError(
                publicMessage: "Could not start a subprocess.",
                detailMessage: "Failed to launch \(request.executable): \(error)"
            )
        }
        process.waitUntilExit()
        let duration = start.duration(to: clock.now)
        try? outputHandle.close()

        let elapsed = Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1e18
        let outputData = (try? Data(contentsOf: outputURL)) ?? Data()
        let outputText = String(decoding: outputData, as: UTF8.self)

        if usesWrapper,
            let statusData = try? Data(contentsOf: statusURL)
        {
            let statusText = String(decoding: statusData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if statusText == "timeout" {
                return ProcessOutcome(
                    exitCode: 124,
                    terminatedBySignal: false,
                    timedOut: true,
                    output: outputText,
                    seconds: elapsed
                )
            }
            if statusText.hasPrefix("signal:") {
                let sig = Int32(statusText.dropFirst("signal:".count)) ?? 1
                return ProcessOutcome(
                    exitCode: 128 + sig,
                    terminatedBySignal: true,
                    timedOut: false,
                    output: outputText,
                    seconds: elapsed
                )
            }
            if statusText.hasPrefix("exit:") {
                let code = Int32(statusText.dropFirst("exit:".count)) ?? process.terminationStatus
                return ProcessOutcome(
                    exitCode: code,
                    terminatedBySignal: false,
                    timedOut: false,
                    output: outputText,
                    seconds: elapsed
                )
            }
        }

        return ProcessOutcome(
            exitCode: process.terminationStatus,
            terminatedBySignal: process.terminationReason == .uncaughtSignal,
            timedOut: false,
            output: outputText,
            seconds: elapsed
        )
    }
}
