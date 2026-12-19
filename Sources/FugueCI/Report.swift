import Foundation

/// Turns a test log into the report CI prints: broken rules first, then known issues, measurements and
/// their warnings, then how long the tier took. Nothing else of the log is printed, because CI's log is
/// public. For a sealed spec a failed line stops at `failed`, without the values it compares.
enum ReportCommand {
    private static let tiers: Set<String> = ["quick", "merge", "complete"]

    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(
            arguments, valued: ["--log", "--tier", "--seconds", "--target-seconds", "--sealed"])
        let log = try Files.text(of: URL(filePath: try options.one("--log")))
        let tier = try options.one("--tier")
        guard tiers.contains(tier) else { throw ToolError("--tier is quick, merge or complete") }
        let seconds = try number(options, "--seconds")
        let target = try number(options, "--target-seconds")
        let sealed = Set(options.all("--sealed"))

        let failed = try NSRegularExpression(
            pattern: #"(?:^|[^A-Za-z0-9])([A-Z][A-Za-z0-9]*) (rules?) ([0-9]+(?:, [0-9]+)*) failed(?:: .*)?$"#)
        let swiftTestingIssue = try NSRegularExpression(
            pattern: #"^✘ Test ([A-Za-z][A-Za-z0-9_]*)\([^)]*\) recorded an issue(?: with .+?)?(?: at [^:]+:[0-9]+:[0-9]+)?: .+$"#)
        let measured = try NSRegularExpression(
            pattern: #"^[A-Z][A-Za-z0-9]* rules? [0-9]+(?:, [0-9]+)*: .*, (?:passed|failed)$"#)

        var failures: [String] = []
        var issues: [String] = []
        var measurements: [String] = []
        let swiftTestingPrefix = "✘ Test "
        for line in Files.lines(of: log) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let whole = NSRange(text.startIndex..., in: text)
            if text.hasPrefix("Known issue: ") {
                appendUnique(text, to: &issues)
            } else if text.hasPrefix("Warning: ") || measured.firstMatch(in: text, range: whole) != nil {
                appendUnique(text, to: &measurements)
            } else if text.hasPrefix(swiftTestingPrefix),
                let match = swiftTestingIssue.firstMatch(in: text, range: whole),
                let nameRange = Range(match.range(at: 1), in: text),
                let rule = RuleTestName(String(text[nameRange]))
            {
                if sealed.contains(rule.spec) {
                    appendUnique(rule.failedLine, to: &failures)
                } else {
                    let rest = text.dropFirst(swiftTestingPrefix.count)
                    appendUnique("\(rule.failedLine): \(rest)", to: &failures)
                }
            } else if text.contains(" failed"), let match = failed.firstMatch(in: text, range: whole),
                let spec = Range(match.range(at: 1), in: text), let noun = Range(match.range(at: 2), in: text),
                let numbers = Range(match.range(at: 3), in: text)
            {
                if sealed.contains(String(text[spec])) {
                    appendUnique("\(text[spec]) \(text[noun]) \(text[numbers]) failed", to: &failures)
                } else {
                    appendUnique(String(text[spec.lowerBound...]), to: &failures)
                }
            }
        }

        var lines = failures + issues + measurements
        lines.append("Tier \(tier) took \(seconds) s")
        if seconds > target { lines.append("Warning: tier \(tier) took \(seconds) s, target \(target) s") }
        return CommandResult(lines: lines, status: 0)
    }

    private static func number(_ options: Arguments, _ name: String) throws -> Int {
        guard let value = Int(try options.one(name)), value >= 0 else { throw ToolError("\(name) is a whole number of seconds") }
        return value
    }

    private static func appendUnique(_ line: String, to lines: inout [String]) {
        if !lines.contains(line) { lines.append(line) }
    }
}
