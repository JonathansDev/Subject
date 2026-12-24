import Foundation
import FugueMutateCore

let output = FugueMutateCLI.run(arguments: Array(CommandLine.arguments.dropFirst()))
if !output.stdout.isEmpty {
    try? FileHandle.standardOutput.write(contentsOf: Data(output.stdout.utf8))
}
if !output.stderr.isEmpty {
    try? FileHandle.standardError.write(contentsOf: Data(output.stderr.utf8))
}
exit(output.exitCode)
