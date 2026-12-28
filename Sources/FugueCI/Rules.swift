import Foundation

/// Compares every file under a `Rules/` folder against a SHA-256 fingerprint list, and compares the
/// rule tests that passed before with those that pass now.
enum RulesCommand {
    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(
            arguments, valued: ["--tests", "--fingerprints", "--passed-before", "--passed-now", "--gate", "--sealed"])
        let gates = options.all("--gate")
        let gateSet = Set(gates)
        let sealed = Set(options.all("--sealed"))
        let files = try Files.list(under: URL(filePath: try options.one("--tests"), directoryHint: .isDirectory))
        let listed = parseFingerprints(try Files.text(of: URL(filePath: try options.one("--fingerprints"))))
        let passedNow = try ruleTestNames(inFile: URL(filePath: try options.one("--passed-now")))
        let beforeURL = URL(filePath: try options.one("--passed-before"))
        let passedBefore =
            try FileManager.default.fileExists(atPath: beforeURL.path(percentEncoded: false))
            ? ruleTestNames(inFile: beforeURL) : []

        var lines: [String] = []
        var blocking = false

        var actual: [String: String] = [:]
        for file in files where file.relativePath.split(separator: "/").dropLast().contains("Rules") {
            actual[file.relativePath] = try Files.sha256Hex(of: file.url)
        }
        for path in Set(listed.keys).union(actual.keys).sorted() {
            switch (listed[path], actual[path]) {
            case (let expected?, let found?): if expected != found { appendUnique("\(label(path, sealed)) was changed", to: &lines) }
            case (_?, nil): appendUnique("\(label(path, sealed)) is missing", to: &lines)
            case (nil, _?): appendUnique("\(label(path, sealed)) is not listed", to: &lines)
            case (nil, nil): break
            }
        }
        blocking = !lines.isEmpty

        // Each rule test with the test targets that hold one of its name.
        var targets: [String: Set<String>] = [:]
        var knownSpecs: Set<String> = []
        for file in files where file.relativePath.hasSuffix(".swift") {
            let target = String(file.relativePath.prefix { $0 != "/" })
            for name in RuleTestName.functionNames(in: try Files.text(of: file.url)) {
                if let rule = RuleTestName(name) {
                    targets[name, default: []].insert(target)
                    knownSpecs.insert(rule.spec)
                }
            }
        }
        let found = Set(targets.keys)
        // Only a test's target says whether its name may be read, for a sealed one may prove an open spec's rules.
        func labels(_ name: String) -> [String] {
            (targets[name] ?? []).sorted().map { label(test: name, isSealed: isSealed($0, sealed)) }
        }

        for spec in gates where !knownSpecs.contains(spec) {
            appendUnique("unknown spec \(spec)", to: &lines)
            blocking = true
        }

        // A rule test that no longer exists left through a change to a rule file, which the fingerprints judge.
        let stopped = passedBefore.intersection(found).subtracting(passedNow).sorted()
        for name in stopped {
            for label in labels(name) { appendUnique("\(label) no longer passes", to: &lines) }
        }
        blocking = blocking || !stopped.isEmpty

        let neverPassed = found.subtracting(passedNow).subtracting(passedBefore).sorted()
        for name in neverPassed {
            for label in labels(name) { appendUnique("\(label) has never passed", to: &lines) }
            if let rule = RuleTestName(name), gateSet.contains(rule.spec) {
                blocking = true
            }
        }

        return CommandResult(lines: lines, status: blocking ? 1 : 0)
    }

    private static func appendUnique(_ line: String, to lines: inout [String]) {
        if !lines.contains(line) { lines.append(line) }
    }

    /// A rule file's path, or for a sealed spec's test folder only where it is, since file names say what
    /// the sealed rules are about.
    private static func label(_ path: String, _ sealed: Set<String>) -> String {
        guard let folder = path.split(separator: "/").first.map(String.init), isSealed(folder, sealed) else { return path }
        return "\(folder)/Rules/(a file)"
    }

    private static func isSealed(_ target: String, _ sealed: Set<String>) -> Bool {
        sealed.contains { target == "\($0)Tests" }
    }

    /// A rule test's name, or for one in a sealed target only its spec and rule numbers.
    private static func label(test name: String, isSealed: Bool) -> String {
        guard isSealed, let rule = RuleTestName(name) else { return name }
        return rule.ruleLabel
    }

    /// What `shasum -a 256` prints: the hash, then the path, which may start with `*` for binary mode.
    private static func parseFingerprints(_ text: String) -> [String: String] {
        var listed: [String: String] = [:]
        for line in Files.lines(of: text) {
            guard let space = line.firstIndex(where: \.isWhitespace) else { continue }
            var path = line[line.index(after: space)...].trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("*") { path.removeFirst() }
            if !path.isEmpty { listed[path] = line[..<space].lowercased() }
        }
        return listed
    }

    /// The rule tests named in a file of test names, one per line. Argument lists after the name are cut.
    private static func ruleTestNames(inFile url: URL) throws -> Set<String> {
        var names: Set<String> = []
        for line in Files.lines(of: try Files.text(of: url)) {
            let name = line.trimmingCharacters(in: .whitespaces).prefix { $0 != "(" }
            if RuleTestName(String(name)) != nil { names.insert(String(name)) }
        }
        return names
    }
}
