import CryptoKit
import Foundation
import Testing

/// Runs the `FugueCI` tool on small made-up repositories. Its commands are in Contracts/FugueCI.md.
@Suite struct ToolRules {
    private final class Marker {}

    private struct Run {
        let lines: [String]
        let status: Int32
    }

    /// Left in the temporary folder: CI throws the whole machine away.
    private struct Folder {
        let url: URL

        init(_ files: [String: String] = [:]) throws {
            url = FileManager.default.temporaryDirectory.appending(path: "FugueCI-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for (path, content) in files { try write(content, to: path) }
        }

        func write(_ content: String, to path: String) throws {
            let file = url.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: file)
        }

        func path(_ relative: String) -> String { url.appending(path: relative).path(percentEncoded: false) }
    }

    /// The tool is built next to the test bundle.
    private func run(_ arguments: [String]) throws -> Run {
        let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
        let process = Process()
        process.executableURL = products.appending(path: "FugueCI")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        return Run(lines: text.split(separator: "\n").map(String.init), status: process.terminationStatus)
    }

    // MARK: Rule 7

    private func coverageFolder() throws -> Folder {
        try Folder([
            "Rules.txt": "Sample: 1-4 | 3 = benchmark sampleR3Speed | 4 = ci Dependencies\n",
            "Tests/SampleTests/Rules/A.swift": "@Test func sampleR1R2Works() {}\n",
            "Benchmarks/Sample/main.swift": "measure(\"sampleR3Speed\")\n",
            "ci.yml": "jobs:\n  check:\n    steps:\n      - name: Dependencies\n        run: 'true'\n",
        ])
    }

    private func coverage(_ folder: Folder, _ more: String...) throws -> Run {
        let base = [
            "coverage", "--list", folder.path("Rules.txt"), "--tests", folder.path("Tests"),
            "--benchmarks", folder.path("Benchmarks"), "--ci", folder.path("ci.yml"),
        ]
        return try run(base + more)
    }

    @Test func fugueCheckR7TestsBenchmarksAndStepsAllProveRules() throws {
        let result = try coverage(coverageFolder(), "--acceptance")
        #expect(!result.lines.contains { $0.contains("has no proof") })
        #expect(result.status == 0)
    }

    @Test func fugueCheckR7AGapFailsOnlyAtAcceptance() throws {
        let folder = try coverageFolder()
        try folder.write("@Test func sampleR2Works() {}\n", to: "Tests/SampleTests/Rules/A.swift")
        let ordinary = try coverage(folder)
        #expect(ordinary.lines.filter { $0.contains("has no proof") } == ["Sample rule 1 has no proof"])
        #expect(ordinary.status == 0)
        let acceptance = try coverage(folder, "--acceptance")
        #expect(acceptance.lines.contains("Sample rule 1 has no proof"))
        #expect(acceptance.status == 1)
    }

    @Test func fugueCheckR7AMissingBenchmarkOrStepIsAGap() throws {
        let folder = try coverageFolder()
        try folder.write("print(1)\n", to: "Benchmarks/Sample/main.swift")
        try folder.write("jobs: {}\n", to: "ci.yml")
        let result = try coverage(folder, "--acceptance")
        #expect(
            result.lines.filter { $0.contains("has no proof") } == [
                "Sample rule 3 has no proof", "Sample rule 4 has no proof",
            ])
        #expect(result.status == 1)
    }

    @Test func fugueCheckR7TheListHoldsOnlyNumbers() throws {
        let folder = try coverageFolder()
        try folder.write("Sample: 1 keeps every version readable\n", to: "Rules.txt")
        #expect(try coverage(folder).status == 1)
    }

    // MARK: Rule 8, rule 9 and rule 12

    @Test func fugueCheckR8R9R12TheReportPutsTheBrokenRuleFirst() throws {
        let folder = try Folder([
            "log.txt": """
            Test run started.
            Known issue: FG-9 the sample flickers now and then
            Sample rule 2: add one item, input 1,000 items, 99th percentile 0.42 ms \
            (median of rounds 0.50, 0.42, 0.40, 0.42), 2000 runs per round, target 1.00 ms, passed
            Test sampleR1Works() recorded an issue
            Sample rule 1 failed: expected "e", got ""
            Test run ended.

            """
        ])
        let log = folder.path("log.txt")
        let late = try run(["report", "--log", log, "--tier", "quick", "--seconds", "700", "--target-seconds", "600"])
        #expect(late.lines.first == "Sample rule 1 failed: expected \"e\", got \"\"")
        #expect(late.lines.contains("Known issue: FG-9 the sample flickers now and then"))
        #expect(late.lines.contains { $0.hasPrefix("Sample rule 2: add one item") })
        #expect(late.lines.contains("Tier quick took 700 s"))
        #expect(late.lines.contains("Warning: tier quick took 700 s, target 600 s"))
        #expect(late.status == 0)

        let onTime = try run(["report", "--log", log, "--tier", "quick", "--seconds", "500", "--target-seconds", "600"])
        #expect(!onTime.lines.contains { $0.hasPrefix("Warning: tier") })
    }

    @Test func fugueCheckR8ASealedSpecShowsOnlyWhichRuleFailed() throws {
        let folder = try Folder([
            "log.txt": """
            Sealed rule 1 failed: expected "e", got ""
            Sample rule 2 failed: expected 3 results, got 2

            """
        ])
        let base = ["report", "--log", folder.path("log.txt"), "--tier", "quick", "--seconds", "1", "--target-seconds", "600"]
        let result = try run(base + ["--sealed", "Sealed"])
        #expect(result.lines.contains("Sealed rule 1 failed"))
        #expect(!result.lines.contains { $0.contains("expected \"e\"") })
        #expect(result.lines.contains("Sample rule 2 failed: expected 3 results, got 2"))
    }

    /// Swift Testing's own lines, as `swift test` prints them in CI, for a rule test that failed.
    private static let swiftTestingLog = """
        ◇ Test run started.
        Known issue: FG-9 the sample flickers now and then
        Sample rule 2: add one item, input 1,000 items, 99th percentile 0.42 ms \
        (median of rounds 0.50, 0.42, 0.40, 0.42), 2000 runs per round, target 1.00 ms, passed
        ◇ Test sampleDetail() started.
        ✔ Test sampleDetail() passed after 0.001 seconds.
        ◇ Test sampleR1Works() started.
        ✘ Test sampleR1Works() recorded an issue at A.swift:3:5: Expectation failed: (count → 2) == 3
        ✘ Test sampleR1Works() failed after 0.002 seconds with 1 issue.
        ◇ Test sealedR3R4RoundTrip(seed:) started.
        ✘ Test sealedR3R4RoundTrip(seed:) recorded an issue with 1 argument seed → 7 at B.swift:9:9: \
        Expectation failed: (text → "ab") == "a"
        ✘ Test sealedR3R4RoundTrip(seed:) failed after 0.003 seconds with 1 issue.
        ✘ Test run with 3 tests in 0 suites failed after 0.006 seconds with 2 issues.

        """

    @Test func fugueCheckR8AFailedRuleTestInSwiftTestingsOwnWordsComesFirst() throws {
        let folder = try Folder(["log.txt": Self.swiftTestingLog])
        let result = try run([
            "report", "--log", folder.path("log.txt"), "--tier", "quick", "--seconds", "1", "--target-seconds", "600",
            "--sealed", "Sealed",
        ])
        let first = try #require(result.lines.first)
        #expect(first.hasPrefix("Sample rule 1 failed: "))
        #expect(first.contains("Expectation failed: (count → 2) == 3"))
        #expect(result.lines.contains("Sealed rules 3, 4 failed"))
        #expect(!result.lines.contains { $0.contains("(text → \"ab\")") || $0.contains("sealedR3R4RoundTrip") })
        // Every rule line comes before the rest, and Swift Testing's own lines are left out.
        let ruleLines = ["Sample rule 1 failed", "Sealed rules 3, 4 failed"]
        let firstOther = try #require(
            result.lines.firstIndex(where: { line in !ruleLines.contains { line.hasPrefix($0) } }))
        #expect(result.lines[firstOther...].allSatisfy { !$0.contains(" failed") || $0.hasSuffix(", failed") })
        #expect(!result.lines.contains { $0.contains("✘") || $0.contains("◇") || $0.contains("✔") })
        #expect(result.status == 0)
    }

    // MARK: Rule 10

    @Test func fugueCheckR10AModuleWithOnlyEnglishPasses() throws {
        let folder = try Folder([
            "A/Texts.swift": """
            /// Not a call: CommandText("Undo", translations: ["ja": "取り消す"])
            let undo = CommandText("Undo")
            let long = CommandText(
                "Say \\"hello\\" twice."
            )
            func text(_ sentence: String) -> CommandText { CommandText(sentence) }
            """
        ])
        let result = try run(["translations", folder.path("A")])
        #expect(result.lines == [])
        #expect(result.status == 0)
    }

    @Test(arguments: [
        (
            "Texts.swift", #"let undo = CommandText("Undo", translations: ["ja": "取り消す"])"#,
            "Texts.swift:1: a text with translations"
        ),
        ("Texts.swift", "\nlet undo = CommandText(\n    \"Undo\",\n    translations: table\n)", "Texts.swift:2: a text with translations"),
        ("Texts.swift", #"let failed = CommandText("Failed: \(reason)")"#, "Texts.swift:1: a text built from parts"),
        ("Texts.swift", #"let failed = CommandText("Failed: " + reason)"#, "Texts.swift:1: a text built from parts"),
        ("Resources/Localizable.xcstrings", #"{"strings": {}}"#, "Resources/Localizable.xcstrings: a translation file"),
        ("Resources/ja.lproj/Other.txt", "x", "Resources/ja.lproj/Other.txt: a translation file"),
    ])
    func fugueCheckR10ATranslationInAModuleFails(path: String, content: String, finding: String) throws {
        let folder = try Folder(["A/\(path)": content])
        let result = try run(["translations", folder.path("A")])
        #expect(result.lines == [finding])
        #expect(result.status == 1)
    }

    @Test func fugueCheckR10ATableKeepsNoSentenceTheFrameworkLost() throws {
        let folder = try Folder([
            "Sources/A/Texts.swift": "let undo = CommandText(\"Undo\")\nlet quoted = CommandText(\"Say \\\"hello\\\".\")\n",
            "Sources/B/Texts.swift": "let redo = CommandText(\n    \"Redo\"\n)\n// CommandText(\"Old\")\n",
            "Localization/ja/Localizable.xcstrings": """
            {"sourceLanguage": "en", "version": "1.0", "strings": {
              "Undo": {"localizations": {"ja": {"stringUnit": {"state": "translated", "value": "取り消す"}}}},
              "Redo": {},
              "Say \\"hello\\".": {}
            }}
            """,
        ])
        let arguments = ["tables", folder.path("Localization"), "--framework", folder.path("Sources")]
        let complete = try run(arguments)
        #expect(complete.lines == [], "a table may still miss translations")
        #expect(complete.status == 0)

        try folder.write(#"{"strings": {"Old": {}, "Undo": {}}}"#, to: "Localization/ko/Localizable.xcstrings")
        let stale = try run(arguments)
        #expect(stale.lines == ["ko/Localizable.xcstrings: Old is not in the framework"])
        #expect(stale.status == 1)
    }

    @Test func fugueCheckR10NoTablesYetIsNoFinding() throws {
        let folder = try Folder(["Sources/A/Texts.swift": "let undo = CommandText(\"Undo\")\n"])
        let result = try run(["tables", folder.path("Localization"), "--framework", folder.path("Sources")])
        #expect(result.lines == [])
        #expect(result.status == 0)
    }

    // MARK: Rule 13

    private static let ruleFile = "@Test func sampleR1Works() {}\n@Test func sampleR2Works() {}\n"

    private func fingerprint(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
    }

    private func rulesFolder(before: String? = "sampleR1Works\n", now: String) throws -> Folder {
        let folder = try Folder([
            "Tests/SampleTests/Rules/A.swift": Self.ruleFile,
            "Tests/SampleTests/Details.swift": "@Test func detail() {}\n",
            "fingerprints.txt": "\(fingerprint(Self.ruleFile))  SampleTests/Rules/A.swift\n",
            "now.txt": now,
        ])
        if let before { try folder.write(before, to: "before.txt") }
        return folder
    }

    private func rules(_ folder: Folder, _ more: String...) throws -> Run {
        try run(
            [
                "rules", "--tests", folder.path("Tests"), "--fingerprints", folder.path("fingerprints.txt"),
                "--passed-before", folder.path("before.txt"), "--passed-now", folder.path("now.txt"),
            ] + more)
    }

    @Test func fugueCheckR13UnfinishedRulesDoNotBlockAMerge() throws {
        let folder = try rulesFolder(now: "sampleR1Works\ndetail\n")
        #expect(try rules(folder).status == 0)
        let acceptance = try rules(folder, "--acceptance")
        #expect(acceptance.lines.contains("sampleR2Works has never passed"))
        #expect(acceptance.status == 1)
    }

    @Test func fugueCheckR13AChangedRuleTestFails() throws {
        let folder = try rulesFolder(now: "sampleR1Works\n")
        try folder.write(Self.ruleFile + "\n", to: "Tests/SampleTests/Rules/A.swift")
        let result = try rules(folder)
        #expect(result.lines.contains("SampleTests/Rules/A.swift was changed"))
        #expect(result.status == 1)
    }

    @Test func fugueCheckR13ARemovedOrAddedRuleFileFails() throws {
        let folder = try rulesFolder(now: "sampleR1Works\n")
        try FileManager.default.moveItem(
            atPath: folder.path("Tests/SampleTests/Rules/A.swift"), toPath: folder.path("Tests/SampleTests/Rules/B.swift")
        )
        let result = try rules(folder)
        #expect(result.lines.contains("SampleTests/Rules/A.swift is missing"))
        #expect(result.lines.contains("SampleTests/Rules/B.swift is not listed"))
        #expect(result.status == 1)
    }

    @Test func fugueCheckR13ARuleTestThatStopsPassingFails() throws {
        let folder = try rulesFolder(now: "sampleR2Works\n")
        let result = try rules(folder)
        #expect(result.lines.contains("sampleR1Works no longer passes"))
        #expect(result.status == 1)
    }

    @Test func fugueCheckR13ANewRepositoryHasNothingToCompareWith() throws {
        let folder = try rulesFolder(before: nil, now: "sampleR1Works\n")
        #expect(try rules(folder).status == 0)
    }

    // MARK: The outline's shared condition 2

    @Test func codeForOneSystemVersionStaysInPlatformFolders() throws {
        let folder = try Folder([
            "Sources/A/Platform/Glass.swift": "if #available(macOS 27, *) {}\n",
            "Sources/A/Plain.swift": "let a = 1\n",
        ])
        #expect(try run(["platform", folder.path("Sources")]).status == 0)
        try folder.write("let a = 1\n#if compiler(>=6.4)\n#endif\n", to: "Sources/A/Plain.swift")
        let result = try run(["platform", folder.path("Sources")])
        #expect(result.status == 1)
        #expect(result.lines.count == 1)
        let line = try #require(result.lines.first)
        #expect(line.hasSuffix("A/Plain.swift:2: #if compiler(>=6.4)"))
    }
}
