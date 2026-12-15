import Foundation

/// Protects the rule tests Claude wrote. Compares every file under a `Rules/` folder with the
/// fingerprints CI got from the Actions variable, and the rule tests that passed before with those
/// that pass now.
enum RulesCommand {
    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(
            arguments, valued: ["--tests", "--fingerprints", "--passed-before", "--passed-now", "--sealed"],
            flagged: ["--acceptance"])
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

        let stopped = passedBefore.subtracting(passedNow).sorted()
        for name in stopped { appendUnique("\(label(test: name, sealed)) no longer passes", to: &lines) }
        blocking = blocking || !stopped.isEmpty

        var found: Set<String> = []
        for file in files where file.relativePath.hasSuffix(".swift") {
            for name in RuleTestName.functionNames(in: try Files.text(of: file.url)) where RuleTestName(name) != nil {
                found.insert(name)
            }
        }
        let neverPassed = found.subtracting(passedNow).subtracting(passedBefore).sorted()
        for name in neverPassed { appendUnique("\(label(test: name, sealed)) has never passed", to: &lines) }
        blocking = blocking || (options.flags.contains("--acceptance") && !neverPassed.isEmpty)

        return CommandResult(lines: lines, status: blocking ? 1 : 0)
    }

    private static func appendUnique(_ line: String, to lines: inout [String]) {
        if !lines.contains(line) { lines.append(line) }
    }

    /// A rule file's path, or for a sealed spec's test folder only where it is, since file names say what
    /// the sealed rules are about.
    private static func label(_ path: String, _ sealed: Set<String>) -> String {
        guard let folder = path.split(separator: "/").first,
            sealed.contains(where: { folder == "\($0)Tests" })
        else { return path }
        return "\(folder)/Rules/(a file)"
    }

    /// A rule test's name, or for a sealed spec only its spec and rule numbers.
    private static func label(test name: String, _ sealed: Set<String>) -> String {
        guard let rule = RuleTestName(name), sealed.contains(rule.spec) else { return name }
        return "\(rule.spec) rule\(rule.rules.count > 1 ? "s" : "") \(rule.rules.map(String.init).joined(separator: ", "))"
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
