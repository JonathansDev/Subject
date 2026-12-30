import CryptoKit
import Foundation
import Testing

/// Details of the `FugueCI` tool that the rule tests in `Rules/ToolRules.swift` do not reach. Like them,
/// it runs the built tool on small made-up folders.
@Suite struct FugueCITests {
    private final class Marker {}

    private struct Run {
        let lines: [String]
        let errorText: String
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
        let errorPipe = Pipe()
        process.standardOutput = output
        process.standardError = errorPipe
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        let errorData = try errorPipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let errorText = String(decoding: errorData, as: UTF8.self)
        return Run(
            lines: text.split(separator: "\n").map(String.init),
            errorText: errorText,
            status: process.terminationStatus
        )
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
        #expect(try coverage(root, "--gate", "Sample").lines.isEmpty)
        try Data("steps:\n  - name: Build\n".utf8).write(to: root.appending(path: "ci.yml"))
        #expect(try coverage(root).lines == ["Sample rule 4 has no proof"])
    }

    @Test func coverageStepNameInQuotesCountsAsProof() throws {
        let root = try folder([
            "Rules.txt": "Sample: 1 | 1 = ci Build step\n",
            "ci.yml": "steps:\n  - name: 'Build step'\n",
        ])
        let result = try coverage(root, "--gate", "Sample")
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
        #expect(try coverage(root, "--gate", "Sample").lines.isEmpty)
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

    @Test func coverageGatesOnlyNamedSpecsDistinguishesTiersAndRejectsUnknownSpec() throws {
        let root = try folder([
            "Rules.txt": "FugueCheck: 1-2\nFugueCheckTiers: 1-2\n",
            "Tests/FugueCheckTests/Rules/Tiers.swift": "@Test func fugueCheckTiersR1R2Works() {}\n",
            "ci.yml": "jobs: {}\n",
        ])

        let gateTiers = try coverage(root, "--gate", "FugueCheckTiers")
        #expect(gateTiers.lines == ["FugueCheck rule 1 has no proof", "FugueCheck rule 2 has no proof"])
        #expect(gateTiers.status == 0)

        let gateCheck = try coverage(root, "--gate", "FugueCheck")
        #expect(gateCheck.lines == ["FugueCheck rule 1 has no proof", "FugueCheck rule 2 has no proof"])
        #expect(gateCheck.status == 1)

        let gateBoth = try coverage(root, "--gate", "FugueCheckTiers", "--gate", "FugueCheck")
        #expect(gateBoth.status == 1)

        let unknown = try coverage(root, "--gate", "MissingSpec")
        #expect(unknown.lines.contains("unknown spec MissingSpec"))
        #expect(unknown.status == 1)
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

    /// A sealed target also holds tests of rules from an open spec, and their names say what it does.
    @Test func rulesATestInASealedTargetShowsOnlyItsRuleWhateverItsSpec() throws {
        let sealedFile = "@Test func sampleR3SecretTopic() {}\n@Test func sampleR4SecretToo() {}\n"
        let openFile = "@Test func sampleR5Open() {}\n@Test func sealedR6Open() {}\n"
        let root = try folder([
            "Tests/SealedTests/Rules/Secret.swift": sealedFile, "Tests/SampleTests/Rules/A.swift": openFile,
        ])
        let list =
            "\(fingerprint(sealedFile))  SealedTests/Rules/Secret.swift\n"
            + "\(fingerprint(openFile))  SampleTests/Rules/A.swift\n"
        let result = try rulesRun(
            root, fingerprints: list, now: "", before: "sampleR3SecretTopic()\nsampleR5Open()\n", "--sealed", "Sealed")
        #expect(
            result.lines == [
                "Sample rule 3 no longer passes", "sampleR5Open no longer passes",
                "Sample rule 4 has never passed", "sealedR6Open has never passed",
            ])
        #expect(result.status == 1)
    }

    @Test func rulesGatesOnlyNamedSpecsDistinguishesTiersAndRejectsUnknownSpec() throws {
        let checkFile = "@Test func fugueCheckR1Passes() {}\n"
        let tiersFile = "@Test func fugueCheckTiersR5Pending() {}\n"
        let root = try folder([
            "Tests/FugueCheckTests/Rules/Check.swift": checkFile,
            "Tests/FugueCheckTests/Rules/Tiers.swift": tiersFile,
        ])
        let list =
            "\(fingerprint(checkFile))  FugueCheckTests/Rules/Check.swift\n"
            + "\(fingerprint(tiersFile))  FugueCheckTests/Rules/Tiers.swift\n"

        // fugueCheckTiersR5Pending belongs to FugueCheckTiers, never to FugueCheck.
        let gateCheck = try rulesRun(root, fingerprints: list, now: "fugueCheckR1Passes\n", "--gate", "FugueCheck")
        #expect(gateCheck.lines == ["fugueCheckTiersR5Pending has never passed"])
        #expect(gateCheck.status == 0)

        let gateTiers = try rulesRun(
            root, fingerprints: list, now: "fugueCheckR1Passes\n", "--gate", "FugueCheckTiers"
        )
        #expect(gateTiers.lines == ["fugueCheckTiersR5Pending has never passed"])
        #expect(gateTiers.status == 1)

        let unknown = try rulesRun(root, fingerprints: list, now: "fugueCheckR1Passes\n", "--gate", "UnknownSpec")
        #expect(unknown.lines.contains("unknown spec UnknownSpec"))
        #expect(unknown.status == 1)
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

    /// The same failing test in an open and in a sealed target. Only the open one may show its name and values.
    @Test func reportATestInASealedTargetShowsOnlyItsRuleWhateverItsSpec() throws {
        let failure = """
            ✘ Test sampleR1Works() recorded an issue at A.swift:3:5: Expectation failed: (secret → 2) == 3
              ↳ Sample rule 2 failed: expected "secret", got ""
            Sample rule 3: open the secret, input 5 lines, 99th percentile 0.42 ms, target 1.00 ms, passed
            Known issue: FG-9 the secret flickers

            """
        let open = try report("== SampleTests.Rules/sampleR1Works()\n" + failure, "--sealed", "Sealed")
        #expect(
            open.lines == [
                "Sample rule 1 failed: sampleR1Works() recorded an issue at A.swift:3:5: Expectation failed: (secret → 2) == 3",
                "Sample rule 2 failed: expected \"secret\", got \"\"",
                "Known issue: FG-9 the secret flickers",
                "Sample rule 3: open the secret, input 5 lines, 99th percentile 0.42 ms, target 1.00 ms, passed",
                "Tier merge took 5 s",
            ])

        let hidden = [
            "Sample rule 1 failed", "Sample rule 2 failed", "Known issue: FG-9",
            "Sample rule 3: a measurement passed", "Tier merge took 5 s",
        ]
        let headers = ["== SealedTests.Rules/sampleR1Works()", "== FUGUE_CORPUS=/files/a.txt SealedTests.Rules/sampleR1Works()"]
        for header in headers {
            #expect(try report("\(header)\n\(failure)", "--sealed", "Sealed").lines == hidden)
        }
        // Words a test prints cannot end its part of the log.
        #expect(try report("\(headers[0])\n== not a test\n\(failure)", "--sealed", "Sealed").lines == hidden)
    }

    /// A line that names a sealed spec stays hidden even under an open target's header.
    @Test func reportASealedSpecStaysHiddenInAnOpenTarget() throws {
        let log = """
            == SampleTests.Rules/sampleR1Works()
            Sealed rule 2 failed: expected "secret", got ""
            Sealed rule 3: open the secret, input 5 lines, 99th percentile 0.42 ms, target 1.00 ms, passed

            """
        #expect(
            try report(log, "--sealed", "Sealed").lines == [
                "Sealed rule 2 failed", "Sealed rule 3: a measurement passed", "Tier merge took 5 s",
            ])
    }

    /// What follows a sealed target's tests, such as an open module's measurements, is judged on its own.
    @Test func reportWhatComesAfterASealedTargetIsShownAgain() throws {
        let measured = "Sample rule 3: open, input 5 lines, 99th percentile 0.42 ms, target 1.00 ms, passed"
        let sealed = "Sealed rule 4: open the secret, input 5 lines, 99th percentile 0.42 ms, target 1.00 ms, passed"
        let log = """
            == SealedTests.Rules/sampleR1Works()
            == SampleBenchmarks
            \(measured)
            == SealedBenchmarks
            \(sealed)

            """
        let result = try report(log, "--sealed", "Sealed")
        #expect(result.lines == [measured, "Sealed rule 4: a measurement passed", "Tier merge took 5 s"])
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
            ["report", "--log", path(root, "none.txt"), "--tier", "push", "--seconds", "1", "--target-seconds", "1"])
        #expect(result.status == 2)
    }

    @Test func toolUnknownCommandStopsWithStatusTwo() throws {
        #expect(try run(["nothing"]).status == 2)
        #expect(try run([]).status == 2)
    }

    @Test func reportRedactsSealedMeasurementsWarningsAndValidatesOptions() throws {
        let log = """
            Sealed rule 11: edit 100k, input 100,000-line document, 99th percentile 0.12 ms \
            (median of rounds 0.12, 0.12, 0.12, 0.12), 2000 runs per round, target 0.50 ms, passed
            Sealed rule 11: edit 5 MB, input 5 MB single-line document, 99th percentile 0.25 ms \
            (median of rounds 0.25, 0.25, 0.25, 0.25), 2000 runs per round, target 0.50 ms, passed
            Warning: Sealed rule 11 (edit 5 MB) is 25% slower than previous (0.25 ms vs 0.20 ms)
            Sealed rule 11: retain 100 snapshots, input 5 MB document, 20000000 bytes, target 15728640 bytes, failed
            Sample rule 10: search, input 1,000 commands, 99th percentile 0.44 ms \
            (median of rounds 0.45, 0.44, 0.44, 0.43), 2000 runs per round, target 0.50 ms, passed
            Warning: Sample rule 10 (search) is 25% slower than previous (0.44 ms vs 0.35 ms)

            """
        let result = try report(log, "--base-seed", "99", "--mode", "explore", "--sealed", "Sealed")
        #expect(result.status == 0)
        #expect(
            result.lines == [
                "Tier merge, base seed 99, explore",
                "Sealed rule 11: a measurement passed",
                "Sealed rule 11: a measurement passed, slower than last time",
                "Sealed rule 11: a measurement failed",
                "Sample rule 10: search, input 1,000 commands, 99th percentile 0.44 ms "
                    + "(median of rounds 0.45, 0.44, 0.44, 0.43), 2000 runs per round, target 0.50 ms, passed",
                "Warning: Sample rule 10 (search) is 25% slower than previous (0.44 ms vs 0.35 ms)",
                "Tier merge took 5 s",
            ]
        )

        #expect(try report("", "--mode", "bad").status == 2)
        #expect(try report("", "--base-seed", "not-a-number").status == 2)
    }

    // MARK: Mutation Report

    private func mutantLine(
        _ number: Int,
        _ result: String,
        generation: String = "macos-26",
        path: String = "Sources/Sample/A.swift",
        function: String = "Sample.add(_:)",
        tests: [String] = [],
        statement: String = "aaaaaaaaaaaa"
    ) -> String {
        let id = String(String(1_000_000_000_000 + number).dropFirst())
        let names = tests.map { "\"\($0)\"" }.joined(separator: ",")
        return """
            {"number":\(number),"id":"\(id)","path":"\(path)","line":\(number * 10),"column":5,\
            "function":"\(function)","kind":"logic","original":"&&","statement":"\(statement)","compiles":true,\
            "generation":"\(generation)","result":"\(result)","tests":[\(names)],"seconds":1.5,"key":"k"}
            """
    }

    @Test func mutationReportTreatsMutantOnOnlyOneGenerationAsNotRunOnTheOther() throws {
        let gen26 =
            [
                mutantLine(1, "caught", generation: "macos-26"),
                mutantLine(2, "caught", generation: "macos-26"),
                mutantLine(3, "survived", generation: "macos-26"),
                mutantLine(4, "notCompiled", generation: "macos-26"),
            ].joined(separator: "\n") + "\n"
        let gen27 = mutantLine(1, "caught", generation: "macos-27") + "\n"

        let root = try folder([
            "gen26.jsonl": gen26,
            "gen27.jsonl": gen27,
            "Equivalent.txt": "",
        ])

        let base = [
            "mutation-report", "--module", "Sample",
            "--results", path(root, "gen26.jsonl"), path(root, "gen27.jsonl"),
            "--equivalent", path(root, "Equivalent.txt"),
        ]
        let ordinary = try run(base)
        #expect(ordinary.status == 0)
        #expect(
            ordinary.lines == [
                "Sample mutation testing: placed 4, caught 1, equivalent 0, survived 1, "
                    + "did not compile 0, not run 2; rules at survivors: none",
                "Sources/Sample/A.swift:30:5: logic survived, mutant 000000000003",
            ]
        )

        let gated = try run(base + ["--gate"])
        #expect(gated.status == 1)
    }

    @Test func mutationReportHandlesEquivalentEntriesWithOddSpacing() throws {
        let results = (1...6).map { mutantLine($0, "survived") }.joined(separator: "\n") + "\n"
        let list = """
               # comment with leading spaces
               \t   
            \t000000000001\t   speed   \taaaaaaaaaaaa   skips  a  cache  
              000000000002    same    aaaaaaaaaaaa\treturns identical value
            000000000003   unreachable   aaaaaaaaaaaa   guarded by earlier check
            000000000004   redundant   aaaaaaaaaaaa   overwritten on next line
            000000000005   unpromised   aaaaaaaaaaaa   debug text only
            000000000006   speed   aaaaaaaaaaaa   \t   
            """
        let root = try folder(["results.jsonl": results, "Equivalent.txt": list])
        let result = try run([
            "mutation-report", "--module", "Sample",
            "--results", path(root, "results.jsonl"),
            "--equivalent", path(root, "Equivalent.txt"),
        ])
        #expect(result.status == 1)
        #expect(
            result.lines == [
                "Sample mutation testing: placed 6, caught 0, equivalent 5, survived 1, "
                    + "did not compile 0, not run 0; rules at survivors: none",
                "Sources/Sample/A.swift:60:5: logic survived, mutant 000000000006",
                "Equivalent.txt:8: not in its form",
            ]
        )
    }

    @Test func mutationReportPrintsZerosForZeroMutants() throws {
        let root = try folder(["results.jsonl": "\n", "Equivalent.txt": "# empty\n"])
        let base = [
            "mutation-report", "--module", "Sample",
            "--results", path(root, "results.jsonl"),
            "--equivalent", path(root, "Equivalent.txt"),
        ]
        let expected = [
            "Sample mutation testing: placed 0, caught 0, equivalent 0, survived 0, "
                + "did not compile 0, not run 0; rules at survivors: none"
        ]
        let ordinary = try run(base)
        #expect(ordinary.lines == expected)
        #expect(ordinary.status == 0)

        let gated = try run(base + ["--gate"])
        #expect(gated.lines == expected)
        #expect(gated.status == 0)
    }

    @Test func mutationReportRejectsUnreadableLineAndHidesDetailsWhenSealed() throws {
        let secretPath = "Sources/SecretCore/InternalRope.swift"
        let secretFunction = "InternalRope.secretJoin(_:)"
        let secretTest = "SecretCoreTests.Rules/secretCoreR1Hidden()"
        let secretStatement = "deadbeefcafe"
        let badLine =
            #"{"id":"000000000002","path":"\#(secretPath)","function":"\#(secretFunction)","tests":["\#(secretTest)"],"statement":"\#(secretStatement)","result":"notAValidResult"}"#
        let root = try folder([
            "results.jsonl": mutantLine(
                1, "caught", path: secretPath, function: secretFunction, tests: [secretTest], statement: secretStatement) + "\n" + badLine
                + "\n",
            "Equivalent.txt": "",
        ])

        let unsealed = try run([
            "mutation-report", "--module", "SecretCore",
            "--results", path(root, "results.jsonl"),
            "--equivalent", path(root, "Equivalent.txt"),
        ])
        #expect(unsealed.status == 1)
        #expect(unsealed.lines == ["results.jsonl:2: cannot read result"])

        let sealed = try run([
            "mutation-report", "--module", "SecretCore",
            "--results", path(root, "results.jsonl"),
            "--equivalent", path(root, "Equivalent.txt"),
            "--sealed",
        ])
        #expect(sealed.status == 1)
        #expect(sealed.lines == ["results:2: cannot read result"])
        let combinedOutput = sealed.lines.joined(separator: "\n") + "\n" + sealed.errorText
        for secret in [secretPath, secretFunction, secretTest, secretStatement, "results.jsonl"] {
            #expect(!combinedOutput.contains(secret))
        }

        // Missing file error under --sealed must also hide the file path.
        let missingPath = path(root, "SecretFolder/missing.jsonl")
        let missing = try run([
            "mutation-report", "--module", "SecretCore",
            "--results", missingPath,
            "--equivalent", path(root, "Equivalent.txt"),
            "--sealed",
        ])
        #expect(missing.status == 2)
        #expect(!missing.errorText.contains("SecretFolder"))
        #expect(!missing.errorText.contains("missing.jsonl"))
    }
}
