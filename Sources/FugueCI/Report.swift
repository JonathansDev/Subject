import Foundation

/// Turns a test log into the report CI prints: optional tier/base-seed/mode header first, then
/// broken rules, then known issues, measurements and their warnings, then how long the tier took.
/// Nothing else of the log is printed, because CI's log is public. For a sealed spec a failed line
/// stops at `failed`, and measurements print only whether they passed, failed, or slowed down.
enum ReportCommand {
    private static let tiers: Set<String> = ["push", "merge", "step", "phase"]
    private static let modes: Set<String> = ["explore", "gate"]

    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(
            arguments,
            valued: ["--log", "--tier", "--seconds", "--target-seconds", "--base-seed", "--mode", "--sealed"]
        )
        let log = try Files.text(of: URL(filePath: try options.one("--log")))
        let tier = try options.one("--tier")
        guard tiers.contains(tier) else { throw ToolError("--tier is push, merge, step or phase") }
        let seconds = try options.wholeNumber("--seconds")
        let target = try options.wholeNumber("--target-seconds")
        let baseSeed = try options.optionalUnsigned("--base-seed")
        let mode = try options.optional("--mode")
        if let mode {
            guard modes.contains(mode) else { throw ToolError("--mode is explore or gate") }
        }
        let sealed = Set(options.all("--sealed"))

        let failed = try NSRegularExpression(
            pattern: #"(?:^|[^A-Za-z0-9])([A-Z][A-Za-z0-9]*) (rules?) ([0-9]+(?:, [0-9]+)*) failed(?:: .*)?$"#)
        let swiftTestingIssue = try NSRegularExpression(
            pattern: #"^✘ Test ([A-Za-z][A-Za-z0-9_]*)\([^)]*\) recorded an issue(?: with .+?)?(?: at [^:]+:[0-9]+:[0-9]+)?: .+$"#)
        let measured = try NSRegularExpression(
            pattern: #"^([A-Z][A-Za-z0-9]*) (rules?) ([0-9]+(?:, [0-9]+)*): .*, (passed|failed)$"#)
        let warningWithRule = try NSRegularExpression(
            pattern: #"^Warning:\s+([A-Z][A-Za-z0-9]*) (rules?) ([0-9]+(?:, [0-9]+)*)\b"#)

        var failures: [String] = []
        var issues: [String] = []
        var measurements: [String] = []
        var lastSealedPassed: (index: Int, ruleLabel: String)?
        let swiftTestingPrefix = "✘ Test "
        for line in Files.lines(of: log) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            let whole = NSRange(text.startIndex..., in: text)
            if text.hasPrefix("Known issue: ") {
                appendUnique(text, to: &issues)
                lastSealedPassed = nil
            } else if let match = measured.firstMatch(in: text, range: whole),
                let specRange = Range(match.range(at: 1), in: text),
                let nounRange = Range(match.range(at: 2), in: text),
                let numbersRange = Range(match.range(at: 3), in: text),
                let outcomeRange = Range(match.range(at: 4), in: text)
            {
                let spec = String(text[specRange])
                let ruleLabel = "\(spec) \(text[nounRange]) \(text[numbersRange])"
                let outcome = String(text[outcomeRange])
                if sealed.contains(spec) {
                    measurements.append("\(ruleLabel): a measurement \(outcome)")
                    lastSealedPassed = outcome == "passed"
                        ? (index: measurements.count - 1, ruleLabel: ruleLabel)
                        : nil
                } else {
                    appendUnique(text, to: &measurements)
                    lastSealedPassed = nil
                }
            } else if text.hasPrefix("Warning: ") {
                if let match = warningWithRule.firstMatch(in: text, range: whole),
                    let specRange = Range(match.range(at: 1), in: text),
                    let nounRange = Range(match.range(at: 2), in: text),
                    let numbersRange = Range(match.range(at: 3), in: text),
                    sealed.contains(String(text[specRange]))
                {
                    let ruleLabel = "\(text[specRange]) \(text[nounRange]) \(text[numbersRange])"
                    let slowerLine = "\(ruleLabel): a measurement passed, slower than last time"
                    if let last = lastSealedPassed, last.ruleLabel == ruleLabel {
                        measurements[last.index] = slowerLine
                    } else {
                        measurements.append(slowerLine)
                    }
                    lastSealedPassed = nil
                } else {
                    let afterWarning = text.dropFirst("Warning: ".count).trimmingCharacters(in: .whitespaces)
                    let firstWord = String(afterWarning.prefix { $0.isLetter || $0.isNumber })
                    if sealed.contains(firstWord) {
                        measurements.append("\(firstWord): a measurement passed, slower than last time")
                    } else {
                        appendUnique(text, to: &measurements)
                    }
                    lastSealedPassed = nil
                }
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
                lastSealedPassed = nil
            } else if text.contains(" failed"), let match = failed.firstMatch(in: text, range: whole),
                let spec = Range(match.range(at: 1), in: text), let noun = Range(match.range(at: 2), in: text),
                let numbers = Range(match.range(at: 3), in: text)
            {
                if sealed.contains(String(text[spec])) {
                    appendUnique("\(text[spec]) \(text[noun]) \(text[numbers]) failed", to: &failures)
                } else {
                    appendUnique(String(text[spec.lowerBound...]), to: &failures)
                }
                lastSealedPassed = nil
            } else {
                lastSealedPassed = nil
            }
        }

        var lines: [String] = []
        if let baseSeed {
            if let mode {
                lines.append("Tier \(tier), base seed \(baseSeed), \(mode)")
            } else {
                lines.append("Tier \(tier), base seed \(baseSeed)")
            }
        } else if let mode {
            lines.append("Tier \(tier), \(mode)")
        }
        lines.append(contentsOf: failures)
        lines.append(contentsOf: issues)
        lines.append(contentsOf: measurements)
        lines.append("Tier \(tier) took \(seconds) s")
        if seconds > target { lines.append("Warning: tier \(tier) took \(seconds) s, target \(target) s") }
        return CommandResult(lines: lines, status: 0)
    }

    private static func appendUnique(_ line: String, to lines: inout [String]) {
        if !lines.contains(line) { lines.append(line) }
    }
}
