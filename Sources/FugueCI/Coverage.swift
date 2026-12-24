import Foundation

/// `Coverage/Rules.txt`: one line per spec, `<Spec>: <first>-<last>`, then for rules proven elsewhere
/// ` | <n> = benchmark <name>` or ` | <n> = ci <step name>`. Only names and numbers may stand in it.
struct RuleList {
    enum Proof: Equatable {
        case benchmark(String)
        case ciStep(String)
    }

    struct Entry {
        let spec: String
        let rules: [Int]
        let proofs: [Int: Proof]
    }

    let entries: [Entry]
    /// Numbers of the lines that hold anything else.
    let badLines: [Int]

    init(_ text: String) {
        var entries: [Entry] = []
        var bad: [Int] = []
        for (index, line) in Files.lines(of: text).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let entry = Self.parse(trimmed) {
                entries.append(entry)
            } else {
                bad.append(index + 1)
            }
        }
        self.entries = entries
        badLines = bad
    }

    private static func parse(_ line: String) -> Entry? {
        let parts = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let head = parts.first, let colon = head.firstIndex(of: ":") else { return nil }
        let spec = String(head[..<colon])
        guard isName(spec), spec.first?.isUppercase == true else { return nil }
        var rules: [Int] = []
        for item in head[head.index(after: colon)...].components(separatedBy: ",") {
            guard let range = numbers(item.trimmingCharacters(in: .whitespaces)) else { return nil }
            rules.append(contentsOf: range)
        }
        guard !rules.isEmpty else { return nil }
        var proofs: [Int: Proof] = [:]
        for part in parts.dropFirst() {
            guard let (number, found) = parseProof(part), rules.contains(number), proofs[number] == nil else { return nil }
            proofs[number] = found
        }
        return Entry(spec: spec, rules: rules, proofs: proofs)
    }

    /// `3` or `1-4`.
    private static func numbers(_ text: String) -> [Int]? {
        let ends = text.components(separatedBy: "-")
        switch ends.count {
        case 1:
            return Int(ends[0]).map { [$0] }
        case 2:
            guard let first = Int(ends[0]), let last = Int(ends[1]), first <= last else { return nil }
            return Array(first...last)
        default:
            return nil
        }
    }

    /// `3 = benchmark sampleR3Speed` or `4 = ci Dependencies`.
    private static func parseProof(_ text: String) -> (Int, Proof)? {
        let sides = text.components(separatedBy: "=")
        guard sides.count == 2, let number = Int(sides[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        let words = sides[1].trimmingCharacters(in: .whitespaces)
        guard let space = words.firstIndex(of: " ") else { return nil }
        let kind = words[..<space]
        let name = words[words.index(after: space)...].trimmingCharacters(in: .whitespaces)
        switch kind {
        case "benchmark" where isName(name): return (number, .benchmark(name))
        case "ci" where isStepName(name): return (number, .ciStep(name))
        default: return nil
        }
    }

    private static func isName(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private static func isStepName(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || " _-.".contains($0)) }
    }
}

enum CoverageCommand {
    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(
            arguments, valued: ["--list", "--tests", "--benchmarks", "--ci", "--gate"])
        let listURL = URL(filePath: try options.one("--list"))
        let list = RuleList(try Files.text(of: listURL))
        guard list.badLines.isEmpty else {
            return CommandResult(
                lines: list.badLines.map { "\(listURL.lastPathComponent):\($0): not only names and numbers" }, status: 1)
        }

        let gates = options.all("--gate")
        let gateSet = Set(gates)
        let knownSpecs = Set(list.entries.map(\.spec))
        var lines: [String] = []
        var hasUnknownGate = false
        for spec in gates where !knownSpecs.contains(spec) {
            let finding = "unknown spec \(spec)"
            if !lines.contains(finding) { lines.append(finding) }
            hasUnknownGate = true
        }

        let provenByTests = try provenRules(in: URL(filePath: try options.one("--tests"), directoryHint: .isDirectory))
        let benchmarkSources = try Files.listIfPresent(
            under: URL(filePath: try options.one("--benchmarks"), directoryHint: .isDirectory)
        ).filter { $0.relativePath.hasSuffix(".swift") }.map { try Files.text(of: $0.url) }
        let steps = stepNames(in: try Files.text(of: URL(filePath: try options.one("--ci"))))

        var gatedGap = false
        for entry in list.entries {
            for rule in entry.rules {
                let proven: Bool
                if provenByTests[entry.spec]?.contains(rule) == true {
                    proven = true
                } else {
                    switch entry.proofs[rule] {
                    case .benchmark(let name): proven = benchmarkSources.contains { $0.contains(name) }
                    case .ciStep(let name): proven = steps.contains(name)
                    case nil: proven = false
                    }
                }
                if !proven {
                    lines.append("\(entry.spec) rule \(rule) has no proof")
                    if gateSet.contains(entry.spec) { gatedGap = true }
                }
            }
        }
        return CommandResult(lines: lines, status: (hasUnknownGate || gatedGap) ? 1 : 0)
    }

    /// The rule numbers each spec's tests carry in their names.
    private static func provenRules(in tests: URL) throws -> [String: Set<Int>] {
        var proven: [String: Set<Int>] = [:]
        for file in try Files.listIfPresent(under: tests) where file.relativePath.hasSuffix(".swift") {
            for name in RuleTestName.functionNames(in: try Files.text(of: file.url)) {
                if let rule = RuleTestName(name) { proven[rule.spec, default: []].formUnion(rule.rules) }
            }
        }
        return proven
    }

    /// The names of the steps that start with `- name:`.
    private static func stepNames(in workflow: String) -> Set<String> {
        var names: Set<String> = []
        for line in Files.lines(of: workflow) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- name:") else { continue }
            var name = trimmed.dropFirst("- name:".count).trimmingCharacters(in: .whitespaces)
            if name.count >= 2, let quote = name.first, quote == "\"" || quote == "'", name.last == quote {
                name = String(name.dropFirst().dropLast())
            }
            names.insert(name)
        }
        return names
    }
}
