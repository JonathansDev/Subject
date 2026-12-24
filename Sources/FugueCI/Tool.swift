import Foundation

/// What a subcommand found: the lines it prints on standard output and its exit status.
struct CommandResult {
    var lines: [String] = []
    var status: Int32 = 0
}

/// A mistake in the command line or an unreadable file. It ends the tool with status 2 and a message on
/// standard error, so it never looks like a finding.
struct ToolError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

enum Tool {
    static let usage =
        "usage: FugueCI coverage|translations|tables|rules|platform|report|mutation-report ... (see Contracts/FugueCI.md)"

    /// Runs the subcommand named first and returns the exit status.
    static func run(_ arguments: [String]) -> Int32 {
        do {
            guard let name = arguments.first else { throw ToolError(usage) }
            let rest = Array(arguments.dropFirst())
            let result: CommandResult
            switch name {
            case "coverage": result = try CoverageCommand.run(rest)
            case "translations": result = try TranslationsCommand.run(rest)
            case "tables": result = try TablesCommand.run(rest)
            case "rules": result = try RulesCommand.run(rest)
            case "platform": result = try PlatformCommand.run(rest)
            case "report": result = try ReportCommand.run(rest)
            case "mutation-report": result = try MutationReportCommand.run(rest)
            default: throw ToolError("unknown command \(name). \(usage)")
            }
            for line in result.lines { print(line) }
            return result.status
        } catch {
            FileHandle.standardError.write(Data("FugueCI: \(error)\n".utf8))
            return 2
        }
    }
}
