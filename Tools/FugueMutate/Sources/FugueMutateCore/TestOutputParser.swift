import Foundation

public struct TestRunClassification: Sendable, Equatable {
    public let started: Bool
    public let skipped: Bool
    public let knownIssue: Bool
    public let crashed: Bool

    public init(started: Bool, skipped: Bool, knownIssue: Bool, crashed: Bool = false) {
        self.started = started
        self.skipped = skipped
        self.knownIssue = knownIssue
        self.crashed = crashed
    }

    public var matched: Bool {
        started || skipped
    }
}

public enum TestOutputParser {
    /// Escapes a `swift test list` identifier into an exact Swift Testing `--filter` regex,
    /// matching `Scripts/Run-Tests.zsh`.
    public static func filterPattern(for testID: String) -> String {
        testID
            .replacingOccurrences(of: ".", with: "\\.")
            .replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
    }

    public static func testFunctionName(from testID: String) -> String {
        let afterSlash = testID.lastIndex(of: "/").map { testID[testID.index(after: $0)...] } ?? testID[...]
        return String(afterSlash.prefix { $0 != "(" })
    }

    public static func testSuiteName(from testID: String) -> String? {
        guard let slashIndex = testID.lastIndex(of: "/") else { return nil }
        let beforeSlash = testID[..<slashIndex]
        guard let dotIndex = beforeSlash.firstIndex(of: ".") else { return nil }
        return String(beforeSlash[beforeSlash.index(after: dotIndex)...])
    }

    public static func parseTestList(_ output: String, module: String) -> [String] {
        let targetPrefix = "\(module)Tests."
        var seen: Set<String> = []
        var tests: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(targetPrefix), line.contains("/") else { continue }
            if seen.insert(line).inserted {
                tests.append(line)
            }
        }
        return tests
    }

    public static func classifyTestOutput(_ output: String, testID: String) -> TestRunClassification {
        let funcName = testFunctionName(from: testID)
        let marker = "Test \(funcName)("
        var started = false
        var skipped = false
        var knownIssue = false
        var crashed = false

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.contains(marker) {
                // `swift test` now and then loses the lines that say a test started, so its end counts too.
                if [" started", " passed after ", " failed after ", " recorded an issue"].contains(where: { line.contains($0) }) {
                    started = true
                }
                if line.contains(" skipped") {
                    skipped = true
                }
            }
            if line.hasPrefix("Known issue:") || line.contains("known issue") {
                knownIssue = true
            }
            if line.contains("Fatal error") || line.contains("unexpected signal code") {
                crashed = true
            }
        }
        return TestRunClassification(
            started: started,
            skipped: skipped,
            knownIssue: knownIssue,
            crashed: crashed
        )
    }
}
