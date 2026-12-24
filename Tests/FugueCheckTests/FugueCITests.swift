import CryptoKit
import Foundation
import Testing

/// Details of the `FugueCI` tool that the rule tests in `Rules/ToolRules.swift` do not reach. Like them,
/// it runs the built tool on small made-up folders.
@Suite struct FugueCITests {
    private final class Marker {}

    private struct Run {
        let lines: [String]
        let status: Int32
    }

    /// Left in the temporary folder: CI throws the whole machine away.
    private func folder(_ files: [String: String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "FugueCITests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (path, content) in files {
            let file = url.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: file)
        }
        return url
    }

    private func path(_ folder: URL, _ relative: String) -> String {
        folder.appending(path: relative).path(percentEncoded: false)
    }

    /// The tool is built next to the test bundle.
    private func run(_ arguments: [String]) throws -> Run {
        let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
        let process = Process()
        process.executableURL = products.appending(path: "FugueCI")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        return Run(lines: text.split(separator: "\n").map(String.init), status: process.terminationStatus)
    }

    // MARK: Coverage

    private func coverage(_ root: URL, _ more: String...) throws -> Run {
        try run(
            [
                "coverage", "--list", path(root, "Rules.txt"), "--tests", path(root, "Tests"),
                "--benchmarks", path(root, "Benchmarks"), "--ci", path(root, "ci.yml"),
            ] + more)
    }

    @Test func coverageRangesAndCommaListsAreExpanded() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1-2, 4 | 4 = ci Build step\n",
            "Tests/SampleTests/A.swift": "@Test func sampleR1R2Works() {}\n",
            "ci.yml": "steps:\n  - name: \"Build step\"\n",
        ])
        #expect(try coverage(root, "--acceptance").lines.isEmpty)
        try Data("steps:\n  - name: Build\n".utf8).write(to: root.appending(path: "ci.yml"))
        #expect(try coverage(root).lines == ["Sample rule 4 has no proof"])
    }

    @Test func coverageStepNameInQuotesCountsAsProof() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1 | 1 = ci Build step\n",
            "ci.yml": "steps:\n  - name: 'Build step'\n",
        ])
        let result = try coverage(root, "--acceptance")
        #expect(result.lines.isEmpty)
        #expect(result.status == 0)
    }

    @Test func coverageGapsFollowTheOrderOfTheList() throws {
        let root = try folder([
            "Rules.txt": "Second: 1-2\nFirst: 1\n",
            "ci.yml": "jobs: {}\n",
        ])
        let result = try coverage(root)
        #expect(result.lines == ["Second rule 1 has no proof", "Second rule 2 has no proof", "First rule 1 has no proof"])
    }

    @Test func coverageTestWithSeveralRulesProvesEachOfThem() throws {
        let root = try folder([
            "Rules.txt": "Sample: 3-4\n",
            "Tests/SampleTests/A.swift": "    @Test func sampleR3R4RoundTrip() throws {}\n",
            "ci.yml": "jobs: {}\n",
        ])
        #expect(try coverage(root, "--acceptance").lines.isEmpty)
    }

    @Test(arguments: [
        "Sample: 1 | 2 = ci Build",
        "Sample: 2-1",
        "Sample 1",
        "sample: 1",
        "Sample: 1 | 1 = benchmark two words",
        "Sample: 1 | 1 = ci a | 1 = ci b",
    ])
    func coverageListLineThatIsNotNamesAndNumbersFails(line: String) throws {
        let root = try folder(["Rules.txt": line + "\n", "ci.yml": "jobs: {}\n"])
        let result = try coverage(root)
        #expect(result.status == 1)
        #expect(result.lines == ["Rules.txt:1: not only names and numbers"])
    }

    @Test func coverageTestNameInsideAStringIsNotATest() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1\n",
            "Tests/SampleTests/A.swift": "let source = \"@Test func sampleR1Works() {}\"\n",
            "ci.yml": "jobs: {}\n",
        ])
        #expect(try coverage(root).lines == ["Sample rule 1 has no proof"])
    }

    @Test func coverageNameWithoutACapitalizedDescriptionIsNotARuleTest() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1\n",
            "Tests/SampleTests/A.swift": "@Test func sampleR1works() {}\n@Test func sampleR1() {}\n",
            "ci.yml": "jobs: {}\n",
        ])
        #expect(try coverage(root).lines == ["Sample rule 1 has no proof"])
    }

    @Test func coverageSpecNamesAreNotMixedUpByPrefix() throws {
        let root = try folder([
            "Rules.txt": "Fugue: 1\nFugueText: 1\n",
            "Tests/T/A.swift": "@Test func fugueTextR1Works() {}\n",
            "ci.yml": "jobs: {}\n",
        ])
        #expect(try coverage(root).lines == ["Fugue rule 1 has no proof"])
    }

    @Test func coverageBenchmarkFolderMayBeMissing() throws {
        let root = try folder(["Rules.txt": "Sample: 1 | 1 = benchmark sampleR1Speed\n", "ci.yml": "jobs: {}\n"])
        #expect(try coverage(root).lines == ["Sample rule 1 has no proof"])
    }

    // MARK: Translations and Tables

    @Test func translationsFindsEveryTranslationFileKindAndSkipsHiddenFolders() throws {
        let root = try folder([
            "A/Localizable.xcstrings": #"{"strings": {}}"#,
            "B/Localizable.strings": "\"a\" = \"b\";\n",
            "C/Localizable.stringsdict": "<plist/>",
            "D/Localizable.loctable": "{}",
            "E/zh-Hant.lproj/Localizable.strings": "\"a\" = \"b\";\n",
            "F/en.lproj/Notes.txt": "x",
            ".build/Localizable.xcstrings": "not json",
        ])
        let result = try run(["translations", path(root, "")])
        #expect(result.status == 1)
        #expect(
            result.lines == [
                "A/Localizable.xcstrings: a translation file",
                "B/Localizable.strings: a translation file",
                "C/Localizable.stringsdict: a translation file",
                "D/Localizable.loctable: a translation file",
                "E/zh-Hant.lproj/Localizable.strings: a translation file",
                "F/en.lproj/Notes.txt: a translation file",
            ]
        )
    }

    @Test func translationsScannerHandlesCommentsStringsAndNestedBrackets() throws {
        let source = """
            /* CommandText("A", translations: ["ja": "a"])
               /* nested CommandText("B" + "C") */
               still comment CommandText("D \\(x)") */
            let ignoredInString = "CommandText(\\"E\\", translations: [:])"
            let rawSafe = CommandText(#"Literal \\(notInterpolated)"#)
            let multilineSafe = CommandText(
                \"\"\"
                Multi
                line
                \"\"\"
            )
            let exprVar = CommandText(helper(1 + 2))
            let nestedWithTranslations = CommandText(
                "Nested",
                translations: makeTable(["ja": "a", "ko": "b"])
            )
            let rawInterpolated = CommandText(##"Bad \\##(reason)"##)
            let joinedLiteral = CommandText("Part 1" + "Part 2")
            """
        let root = try folder(["Module/Texts.swift": source])
        let result = try run(["translations", path(root, "Module")])
        #expect(result.status == 1)
        #expect(
            result.lines == [
                "Texts.swift:13: a text with translations",
                "Texts.swift:17: a text built from parts",
                "Texts.swift:18: a text built from parts",
            ]
        )
    }

    @Test func tablesDecodesEscapesRawAndMultilineLiteralsAndRejectsBadCatalog() throws {
        let source = """
            let escaped = CommandText("Tab\\tQuote\\"Slash\\\\Apos\\'Uni\\u{00E9}\\nEnd")
            let raw = CommandText(#"Raw \\"keep\\""#)
            let multi = CommandText(
                \"\"\"
                Line \\
                one
                Line two
                \"\"\"
            )
            """
        let validCatalog = """
            {"sourceLanguage": "en", "version": "1.0", "strings": {
              "Tab\\tQuote\\"Slash\\\\Apos'Uni\\u00e9\\nEnd": {},
              "Raw \\\\\\"keep\\\\\\"": {},
              "Line one\\nLine two": {}
            }}
            """
        let root = try folder([
            "Sources/M/Texts.swift": source,
            "Localization/ja/Localizable.xcstrings": validCatalog,
            "Localization/.build/Bad.xcstrings": "not json",
        ])
        let ok = try run(["tables", path(root, "Localization"), "--framework", path(root, "Sources")])
        #expect(ok.lines == [])
        #expect(ok.status == 0)

        try Data("not json".utf8).write(to: root.appending(path: "Localization/ja/Localizable.xcstrings"))
        let bad = try run(["tables", path(root, "Localization"), "--framework", path(root, "Sources")])
        #expect(bad.status == 1)
        #expect(bad.lines == ["ja/Localizable.xcstrings: cannot be read as a String Catalog"])
    }

    // MARK: Rules

    private static let ruleFile = "@Test func sampleR1Works() {}\n"

    private func rulesRun(_ root: URL, fingerprints: String, now: String, before: String? = nil, _ more: String...) throws -> Run {
        try Data(fingerprints.utf8).write(to: root.appending(path: "fingerprints.txt"))
        try Data(now.utf8).write(to: root.appending(path: "now.txt"))
        if let before { try Data(before.utf8).write(to: root.appending(path: "before.txt")) }
        return try run(
            [
                "rules", "--tests", path(root, "Tests"), "--fingerprints", path(root, "fingerprints.txt"),
                "--passed-before", path(root, "before.txt"), "--passed-now", path(root, "now.txt"),
            ] + more)
    }

    private func fingerprint(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
    }

    @Test func rulesBinaryModeMarkInFingerprintsIsAccepted() throws {
        let root = try folder(["Tests/SampleTests/Rules/A.swift": Self.ruleFile])
        let list = "\(fingerprint(Self.ruleFile)) *SampleTests/Rules/A.swift\n"
        let result = try rulesRun(root, fingerprints: list, now: "sampleR1Works\n")
        #expect(result.lines.isEmpty)
        #expect(result.status == 0)
    }

    @Test func rulesEmptyFingerprintListLeavesEveryRuleFileUnlisted() throws {
        let root = try folder([
            "Tests/SampleTests/Rules/A.swift": Self.ruleFile, "Tests/SampleTests/Rules/Deep/B.swift": Self.ruleFile,
        ])
        let result = try rulesRun(root, fingerprints: "", now: "sampleR1Works\n")
        #expect(
            result.lines.filter { $0.hasSuffix("is not listed") } == [
                "SampleTests/Rules/A.swift is not listed", "SampleTests/Rules/Deep/B.swift is not listed",
            ])
        #expect(result.status == 1)
    }

    @Test func rulesFileOutsideRulesNeedsNoFingerprint() throws {
        let root = try folder(["Tests/SampleTests/Details.swift": "@Test func detail() {}\n", "Tests/.DS_Store": "x"])
        let result = try rulesRun(root, fingerprints: "", now: "detail\n")
        #expect(result.lines.isEmpty)
        #expect(result.status == 0)
    }

    @Test func rulesTestNamesInPassedFilesLoseTheirArguments() throws {
        let root = try folder(["Tests/SampleTests/Rules/A.swift": Self.ruleFile])
        let list = "\(fingerprint(Self.ruleFile))  SampleTests/Rules/A.swift\n"
        let before = try rulesRun(root, fingerprints: list, now: "sampleR1Works(value:)\n", before: "sampleR1Works()\n")
        #expect(before.lines.isEmpty)
        #expect(before.status == 0)
    }

    @Test func rulesTestThatNeverPassedIsListedButDoesNotStopAnOrdinaryRun() throws {
        let root = try folder(["Tests/SampleTests/Rules/A.swift": Self.ruleFile])
        let list = "\(fingerprint(Self.ruleFile))  SampleTests/Rules/A.swift\n"
        let result = try rulesRun(root, fingerprints: list, now: "")
        #expect(result.lines == ["sampleR1Works has never passed"])
        #expect(result.status == 0)
    }

    /// A rule test can only disappear through a change to a rule file, which the fingerprint check already
    /// judges; once the new fingerprints are stored, the old name is not a test that stopped passing.
    @Test func rulesRuleTestRenamedInAStoredRuleFileIsNotReportedAsStopped() throws {
        let root = try folder(["Tests/SampleTests/Rules/A.swift": Self.ruleFile])
        let list = "\(fingerprint(Self.ruleFile))  SampleTests/Rules/A.swift\n"
        let result = try rulesRun(root, fingerprints: list, now: "sampleR1Works\n", before: "sampleR1OldName\n")
        #expect(result.lines.isEmpty)
        #expect(result.status == 0)
    }

    @Test func rulesSealedSpecShowsNeitherRuleFileNamesNorTestNames() throws {
        let root = try folder(["Tests/SealedTests/Rules/Secret.swift": "@Test func sealedR3R4SecretTopic() {}\n"])
        let result = try rulesRun(
            root, fingerprints: "\(fingerprint("other"))  SealedTests/Rules/Secret.swift\n", now: "",
            before: "sealedR3R4SecretTopic()\n", "--sealed", "Sealed")
        #expect(result.lines == ["SealedTests/Rules/(a file) was changed", "Sealed rules 3, 4 no longer passes"])
        #expect(result.status == 1)
    }

    // MARK: Platform

    @Test func platformCodeForOneSystemVersionIsFoundWhateverItsForm() throws {
        let root = try folder([
            "A/Platform/Deep/Inside.swift": "if #available(macOS 27, *) {}\n",
            "A/One.swift": "@available(macOS 27, *)\nfunc one() {}\n",
            "A/Two.swift": "// #available is only mentioned here\nlet a = 1\r\n#if compiler(>=6.4)\r\n#endif\n",
        ])
        let result = try run(["platform", path(root, "")])
        #expect(result.status == 1)
        #expect(result.lines == ["A/One.swift:1: @available(macOS 27, *)", "A/Two.swift:3: #if compiler(>=6.4)"])
    }

    @Test func platformNonSwiftFileIsLeftAlone() throws {
        let root = try folder(["A/Notes.md": "#available\n"])
        #expect(try run(["platform", path(root, "")]).status == 0)
    }

    // MARK: Report

    private func report(_ log: String, _ more: String...) throws -> Run {
        let root = try folder(["log.txt": log])
        return try run(
            ["report", "--log", path(root, "log.txt"), "--tier", "merge", "--seconds", "5", "--target-seconds", "5"] + more)
    }

    @Test func reportFailureThatSwiftTestingIndentsIsFound() throws {
        let result = try report("✘ Test sampleR1Works() recorded an issue\n  ↳ Sample rule 1 failed: expected 1, got 2\n")
        #expect(result.lines.first == "Sample rule 1 failed: expected 1, got 2")
    }

    @Test func reportFailureOfSeveralRulesIsFound() throws {
        let result = try report("Sample rules 3, 4 failed: a, b\n", "--sealed", "Sample")
        #expect(result.lines.first == "Sample rules 3, 4 failed")
    }

    @Test func reportFailureThatAppearsTwiceIsPrintedOnce() throws {
        let result = try report("Sample rule 1 failed: x\nSample rule 1 failed: x\n")
        #expect(result.lines.filter { $0.hasPrefix("Sample rule 1 failed") }.count == 1)
    }

    @Test func reportFailedMeasurementIsNotTakenForAFailedRule() throws {
        let line =
            "Sample rule 1: open, input a file, 99th percentile 9.00 ms "
            + "(median of rounds 9.00, 9.00, 9.00, 9.00), 5 runs per round, target 1.00 ms, attempt 2, failed"
        let result = try report(line + "\n")
        #expect(result.lines == [line, "Tier merge took 5 s"])
    }

    @Test func reportSwiftTestingKnownIssuesAndNonRuleIssuesAreExcluded() throws {
        let log = """
            ◇ Test detailCheck() started.
            ✘ Test detailCheck() recorded an issue at Detail.swift:4:5: Expectation failed: (1) == 2
            ✔ Test sampleR9Intermittent() recorded a known issue at Rules.swift:12:5: Expectation failed: (1) == 2
            Known issue: FG-0 intermittent check
            ✘ Test sampleR2R3Multi(a:b:) recorded an issue with 2 arguments a → "x:y", b → 3 at Rules.swift:20:5: Expectation failed
            ✘ Test sealedR4Secret(seed:) recorded an issue with 1 argument seed → 9 at Secret.swift:8:5: Expectation failed: (secret → 1) == 2

            """
        let result = try report(log, "--sealed", "Sealed")
        #expect(result.lines.count == 4)
        #expect(
            result.lines[0]
                == "Sample rules 2, 3 failed: sampleR2R3Multi(a:b:) recorded an issue with 2 arguments a → \"x:y\", b → 3 at Rules.swift:20:5: Expectation failed"
        )
        #expect(result.lines[1] == "Sealed rule 4 failed")
        #expect(result.lines[2] == "Known issue: FG-0 intermittent check")
        #expect(result.lines[3] == "Tier merge took 5 s")
    }

    @Test func reportKeepsFourRoundMeasurementWithAttemptAndWarning() throws {
        let measured =
            "FugueCommands rule 10: search per keystroke, input 1,000 random commands, 99th percentile 0.44 ms "
            + "(median of rounds 0.45, 0.44, 0.44, 0.43), 2000 runs per round, target 0.50 ms, attempt 2, passed"
        let warning = "Warning: FugueCommands rule 10 (search per keystroke) is 25% slower than previous (0.44 ms vs 0.35 ms)"
        let result = try report("\(measured)\n\(warning)\n")
        #expect(result.lines == [measured, warning, "Tier merge took 5 s"])
    }

    @Test func reportKnownIssueAndWarningAreKeptInTheirOrder() throws {
        let log = "Warning: Sample rule 1 is 25% slower\nKnown issue: FG-9 flickers\nnoise\n"
        let result = try report(log)
        #expect(result.lines == ["Known issue: FG-9 flickers", "Warning: Sample rule 1 is 25% slower", "Tier merge took 5 s"])
    }

    @Test func reportTierOnTargetGetsNoWarning() throws {
        #expect(try report("").lines == ["Tier merge took 5 s"])
    }

    @Test func reportUnknownTierIsAMistakeInTheCommandLine() throws {
        let root = try folder(["log.txt": ""])
        let result = try run(
            ["report", "--log", path(root, "log.txt"), "--tier", "slow", "--seconds", "1", "--target-seconds", "1"])
        #expect(result.status == 2)
        #expect(result.lines.isEmpty)
    }

    @Test func reportMissingLogIsAMistakeInTheCommandLine() throws {
        let root = try folder([:])
        let result = try run(
            ["report", "--log", path(root, "none.txt"), "--tier", "quick", "--seconds", "1", "--target-seconds", "1"])
        #expect(result.status == 2)
    }

    @Test func toolUnknownCommandStopsWithStatusTwo() throws {
        #expect(try run(["nothing"]).status == 2)
        #expect(try run([]).status == 2)
    }
}
