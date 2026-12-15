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

    @Test func fugueCheckR7RangesAndCommaListsAreExpanded() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1-2, 4 | 4 = ci Build step\n",
            "Tests/SampleTests/A.swift": "@Test func sampleR1R2Works() {}\n",
            "ci.yml": "steps:\n  - name: \"Build step\"\n",
        ])
        #expect(try coverage(root, "--acceptance").lines.isEmpty)
        try Data("steps:\n  - name: Build\n".utf8).write(to: root.appending(path: "ci.yml"))
        #expect(try coverage(root).lines == ["Sample rule 4 has no proof"])
    }

    @Test func fugueCheckR7AStepNameInQuotesCountsAsProof() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1 | 1 = ci Build step\n",
            "ci.yml": "steps:\n  - name: 'Build step'\n",
        ])
        let result = try coverage(root, "--acceptance")
        #expect(result.lines.isEmpty)
        #expect(result.status == 0)
    }

    @Test func fugueCheckR7GapsFollowTheOrderOfTheList() throws {
        let root = try folder([
            "Rules.txt": "Second: 1-2\nFirst: 1\n",
            "ci.yml": "jobs: {}\n",
        ])
        let result = try coverage(root)
        #expect(result.lines == ["Second rule 1 has no proof", "Second rule 2 has no proof", "First rule 1 has no proof"])
    }

    @Test func fugueCheckR7ATestWithSeveralRulesProvesEachOfThem() throws {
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
    func fugueCheckR7AListLineThatIsNotNamesAndNumbersFails(line: String) throws {
        let root = try folder(["Rules.txt": line + "\n", "ci.yml": "jobs: {}\n"])
        let result = try coverage(root)
        #expect(result.status == 1)
        #expect(result.lines == ["Rules.txt:1: not only names and numbers"])
    }

    @Test func fugueCheckR7ATestNameInsideAStringIsNotATest() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1\n",
            "Tests/SampleTests/A.swift": "let source = \"@Test func sampleR1Works() {}\"\n",
            "ci.yml": "jobs: {}\n",
        ])
        #expect(try coverage(root).lines == ["Sample rule 1 has no proof"])
    }

    @Test func fugueCheckR7ANameWithoutACapitalizedDescriptionIsNotARuleTest() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1\n",
            "Tests/SampleTests/A.swift": "@Test func sampleR1works() {}\n@Test func sampleR1() {}\n",
            "ci.yml": "jobs: {}\n",
        ])
        #expect(try coverage(root).lines == ["Sample rule 1 has no proof"])
    }

    @Test func fugueCheckR7ASpecNamesAreNotMixedUpByPrefix() throws {
        let root = try folder([
            "Rules.txt": "Fugue: 1\nFugueText: 1\n",
            "Tests/T/A.swift": "@Test func fugueTextR1Works() {}\n",
            "ci.yml": "jobs: {}\n",
        ])
        #expect(try coverage(root).lines == ["Fugue rule 1 has no proof"])
    }

    @Test func fugueCheckR7ABenchmarkFolderMayBeMissing() throws {
        let root = try folder(["Rules.txt": "Sample: 1 | 1 = benchmark sampleR1Speed\n", "ci.yml": "jobs: {}\n"])
        #expect(try coverage(root).lines == ["Sample rule 1 has no proof"])
    }

    // MARK: Translations

    @Test func fugueCheckR10VariationsAreCheckedAndRegionsAreAccepted() throws {
        let catalog = """
            {"sourceLanguage": "en", "version": "1.0", "strings": {
              "Files": {"localizations": {"zh-Hant-TW": {"variations": {"plural": {
                "one": {"stringUnit": {"state": "translated", "value": "一個檔案"}},
                "other": {"stringUnit": {"state": "needs_review", "value": "檔案"}}}}}}},
              "Name": {"localizations": {"zh-Hant-TW": {"stringUnit": {"state": "translated", "value": "名稱"}}}}
            }}
            """
        let root = try folder(["A/Localizable.xcstrings": catalog])
        let result = try run(["translations", path(root, "")])
        #expect(result.status == 1)
        #expect(result.lines == ["A/Localizable.xcstrings: Files needs review"])
    }

    @Test func fugueCheckR10AStringThatIsNotTranslatedIsSkipped() throws {
        let catalog = """
            {"sourceLanguage": "en", "version": "1.0", "strings": {
              "Fugue": {"shouldTranslate": false},
              "Open": {"localizations": {"zh-Hant": {"stringUnit": {"state": "translated", "value": "開啟"}}}}
            }}
            """
        let root = try folder(["Localizable.xcstrings": catalog])
        let result = try run(["translations", path(root, "")])
        #expect(result.status == 0)
        #expect(result.lines.isEmpty)
    }

    @Test(arguments: [
        #"{"state": "new", "value": "重做"}"#,
        #"{"state": "translated", "value": ""}"#,
    ])
    func fugueCheckR10AnUntranslatedUnitHasNoTraditionalChinese(unit: String) throws {
        let catalog = #"{"strings": {"Redo": {"localizations": {"zh-Hant": {"stringUnit": \#(unit)}}}}}"#
        let root = try folder(["Localizable.xcstrings": catalog])
        let result = try run(["translations", path(root, "")])
        #expect(result.lines == ["Localizable.xcstrings: Redo has no Traditional Chinese"])
    }

    @Test func fugueCheckR10ACatalogThatIsNotJSONFails() throws {
        let root = try folder(["Localizable.xcstrings": "not json"])
        let result = try run(["translations", path(root, "")])
        #expect(result.status == 1)
        #expect(result.lines == ["Localizable.xcstrings: cannot be read as a String Catalog"])
    }

    @Test func fugueCheckR10HiddenFoldersAreNotSearched() throws {
        let root = try folder([".build/Localizable.xcstrings": "not json", "Notes.txt": "x"])
        #expect(try run(["translations", path(root, "")]).status == 0)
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

    @Test func fugueCheckR13ABinaryModeMarkInTheFingerprintsIsAccepted() throws {
        let root = try folder(["Tests/SampleTests/Rules/A.swift": Self.ruleFile])
        let list = "\(fingerprint(Self.ruleFile)) *SampleTests/Rules/A.swift\n"
        let result = try rulesRun(root, fingerprints: list, now: "sampleR1Works\n")
        #expect(result.lines.isEmpty)
        #expect(result.status == 0)
    }

    @Test func fugueCheckR13AnEmptyFingerprintListLeavesEveryRuleFileUnlisted() throws {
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

    @Test func fugueCheckR13AFileOutsideRulesNeedsNoFingerprint() throws {
        let root = try folder(["Tests/SampleTests/Details.swift": "@Test func detail() {}\n", "Tests/.DS_Store": "x"])
        let result = try rulesRun(root, fingerprints: "", now: "detail\n")
        #expect(result.lines.isEmpty)
        #expect(result.status == 0)
    }

    @Test func fugueCheckR13ATestNamesInPassedFilesLoseTheirArguments() throws {
        let root = try folder(["Tests/SampleTests/Rules/A.swift": Self.ruleFile])
        let list = "\(fingerprint(Self.ruleFile))  SampleTests/Rules/A.swift\n"
        let before = try rulesRun(root, fingerprints: list, now: "sampleR1Works(value:)\n", before: "sampleR1Works()\n")
        #expect(before.lines.isEmpty)
        #expect(before.status == 0)
    }

    @Test func fugueCheckR13ATestThatNeverPassedIsListedButDoesNotStopAnOrdinaryRun() throws {
        let root = try folder(["Tests/SampleTests/Rules/A.swift": Self.ruleFile])
        let list = "\(fingerprint(Self.ruleFile))  SampleTests/Rules/A.swift\n"
        let result = try rulesRun(root, fingerprints: list, now: "")
        #expect(result.lines == ["sampleR1Works has never passed"])
        #expect(result.status == 0)
    }

    @Test func fugueCheckR8ASealedSpecShowsNeitherRuleFileNamesNorTestNames() throws {
        let root = try folder(["Tests/SealedTests/Rules/Secret.swift": "@Test func sealedR3R4SecretTopic() {}\n"])
        let result = try rulesRun(
            root, fingerprints: "\(fingerprint("other"))  SealedTests/Rules/Secret.swift\n", now: "",
            before: "sealedR3R4SecretTopic()\n", "--sealed", "Sealed")
        #expect(result.lines == ["SealedTests/Rules/(a file) was changed", "Sealed rules 3, 4 no longer passes"])
        #expect(result.status == 1)
    }

    // MARK: Platform

    @Test func codeForOneSystemVersionIsFoundWhateverItsForm() throws {
        let root = try folder([
            "A/Platform/Deep/Inside.swift": "if #available(macOS 27, *) {}\n",
            "A/One.swift": "@available(macOS 27, *)\nfunc one() {}\n",
            "A/Two.swift": "// #available is only mentioned here\nlet a = 1\r\n#if compiler(>=6.4)\r\n#endif\n",
        ])
        let result = try run(["platform", path(root, "")])
        #expect(result.status == 1)
        #expect(result.lines == ["A/One.swift:1: @available(macOS 27, *)", "A/Two.swift:3: #if compiler(>=6.4)"])
    }

    @Test func codeForOneSystemVersionInAFileThatIsNotSwiftIsLeftAlone() throws {
        let root = try folder(["A/Notes.md": "#available\n"])
        #expect(try run(["platform", path(root, "")]).status == 0)
    }

    // MARK: Report

    private func report(_ log: String, _ more: String...) throws -> Run {
        let root = try folder(["log.txt": log])
        return try run(
            ["report", "--log", path(root, "log.txt"), "--tier", "merge", "--seconds", "5", "--target-seconds", "5"] + more)
    }

    @Test func fugueCheckR8AFailureThatSwiftTestingIndentsIsFound() throws {
        let result = try report("✘ Test sampleR1Works() recorded an issue\n  ↳ Sample rule 1 failed: expected 1, got 2\n")
        #expect(result.lines.first == "Sample rule 1 failed: expected 1, got 2")
    }

    @Test func fugueCheckR8AFailureOfSeveralRulesIsFound() throws {
        let result = try report("Sample rules 3, 4 failed: a, b\n", "--sealed", "Sample")
        #expect(result.lines.first == "Sample rules 3, 4 failed")
    }

    @Test func fugueCheckR8AFailureThatAppearsTwiceIsPrintedOnce() throws {
        let result = try report("Sample rule 1 failed: x\nSample rule 1 failed: x\n")
        #expect(result.lines.filter { $0.hasPrefix("Sample rule 1 failed") }.count == 1)
    }

    @Test func fugueCheckR8AFailedMeasurementIsNotTakenForAFailedRule() throws {
        let line = "Sample rule 1: open, input a file, 99th percentile 9.00 ms over 5 runs, target 1.00 ms, failed"
        let result = try report(line + "\n")
        #expect(result.lines == [line, "Tier merge took 5 s"])
    }

    @Test func fugueCheckR9AKnownIssueAndAWarningAreKeptInTheirOrder() throws {
        let log = "Warning: Sample rule 1 is 25% slower\nKnown issue: FG-9 flickers\nnoise\n"
        let result = try report(log)
        #expect(result.lines == ["Known issue: FG-9 flickers", "Warning: Sample rule 1 is 25% slower", "Tier merge took 5 s"])
    }

    @Test func fugueCheckR12ATierOnTheTargetGetsNoWarning() throws {
        #expect(try report("").lines == ["Tier merge took 5 s"])
    }

    @Test func fugueCheckR12AnUnknownTierIsAMistakeInTheCommandLine() throws {
        let root = try folder(["log.txt": ""])
        let result = try run(
            ["report", "--log", path(root, "log.txt"), "--tier", "slow", "--seconds", "1", "--target-seconds", "1"])
        #expect(result.status == 2)
        #expect(result.lines.isEmpty)
    }

    @Test func fugueCheckR12AMissingLogIsAMistakeInTheCommandLine() throws {
        let root = try folder([:])
        let result = try run(
            ["report", "--log", path(root, "none.txt"), "--tier", "quick", "--seconds", "1", "--target-seconds", "1"])
        #expect(result.status == 2)
    }

    @Test func fugueCheckR12AnUnknownCommandStopsWithStatusTwo() throws {
        #expect(try run(["nothing"]).status == 2)
        #expect(try run([]).status == 2)
    }
}
