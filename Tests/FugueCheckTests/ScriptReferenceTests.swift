import Foundation
import FugueCheck
import Testing

/// Internal detail tests for `Script/` and `Reference/` in `FugueCheck`.
@MainActor
@Suite struct ScriptReferenceTests {
    // MARK: - Script JSON round-trip

    @Test func scriptEncodesAndDecodesAllStepAndValueKinds() throws {
        let allValues: [String: ScriptValue] = [
            "text": .text("台北\r\n𠮷👨‍👩‍👧"),
            "integer": .integer(-42),
            "boolean": .boolean(true),
            "choice": .choice("word"),
            "position": .position(7),
            "range": .range(2..<9),
        ]
        var steps: [ScriptStep] = [
            .type("hello"),
            .paste("line1\r\nline2"),
            .commitInput("繁體中文"),
            .select([ScriptSelection(anchor: 4, head: 1)]),
            .addSelection(.caret(6)),
            .command("customCommand", allValues),
            .undo,
            .redo,
            .expectText("expected"),
            .expectSelections([.caret(0), ScriptSelection(anchor: 2, head: 5)]),
            .expectUndoSteps(3),
        ]
        for direction in CaretMove.allCases {
            steps.append(.move(direction))
        }

        let original = Script(start: "𠮷\u{000D}\u{000A}🇹🇼", steps)
        let firstData = try original.encoded()
        let secondData = try original.encoded()
        #expect(firstData == secondData)

        let decoded = try Script(decoding: firstData)
        #expect(decoded == original)
    }

    @Test func scriptDecodingInvalidJSONThrows() {
        #expect(throws: (any Error).self) {
            _ = try Script(decoding: Data("not json".utf8))
        }
    }

    // MARK: - Caret movement and ScriptRunner expectations

    @Test func verticalMovementPreservesStickyColumnAcrossShortLine() async throws {
        let script = Script(
            start: "abcdef\nx\n123456",
            [
                .select([.caret(5)]),
                .move(.down),
                .expectSelections([.caret(8)]),
                .move(.down),
                .expectSelections([.caret(14)]),
                .move(.up),
                .expectSelections([.caret(8)]),
                .move(.up),
                .expectSelections([.caret(5)]),
                .move(.left),
                .expectSelections([.caret(4)]),
                .move(.down),
                .expectSelections([.caret(8)]),
                .move(.down),
                .expectSelections([.caret(13)]),
            ]
        )
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    @Test func verticalMovementAtDocumentBoundariesReachesEnds() async throws {
        let script = Script(
            start: "first\nsecond",
            [
                .select([.caret(3)]),
                .move(.up),
                .expectSelections([.caret(0)]),
                .move(.down),
                .expectSelections([.caret(6)]),
                .move(.right),
                .move(.down),
                .expectSelections([.caret(12)]),
            ]
        )
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    @Test func horizontalMovementCollapsesForwardAndBackwardSelections() async throws {
        let script = Script(
            start: "abcdef",
            [
                .select([ScriptSelection(anchor: 1, head: 4)]),
                .move(.left),
                .expectSelections([.caret(1)]),
                .select([ScriptSelection(anchor: 4, head: 1)]),
                .move(.left),
                .expectSelections([.caret(1)]),
                .select([ScriptSelection(anchor: 1, head: 4)]),
                .move(.right),
                .expectSelections([.caret(4)]),
                .select([ScriptSelection(anchor: 4, head: 1)]),
                .move(.right),
                .expectSelections([.caret(4)]),
            ]
        )
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    @Test func movementHandlesAllLineBreakStylesAndEmptyDocument() async throws {
        let emptyMoves = CaretMove.allCases.flatMap { direction -> [ScriptStep] in
            [.move(direction), .expectSelections([.caret(0)])]
        }
        _ = try await run(Script(start: "", emptyMoves), makeTarget: SimpleTextModel.init)

        // Characters: a(0) \r(1) b(2) \r\n(3) c(4) \n(5)
        let mixedLines = Script(
            start: "a\rb\r\nc\n",
            [
                .move(.documentEnd),
                .expectSelections([.caret(6)]),
                .move(.lineStart),
                .expectSelections([.caret(6)]),
                .move(.up),
                .expectSelections([.caret(4)]),
                .move(.lineEnd),
                .expectSelections([.caret(5)]),
                .move(.up),
                .expectSelections([.caret(3)]),
                .move(.up),
                .expectSelections([.caret(1)]),
            ]
        )
        _ = try await run(mixedLines, makeTarget: SimpleTextModel.init)
    }

    @Test func movementStepsByGraphemeClusterForComplexCharacters() async throws {
        // 5 grapheme clusters: e+acute(0), supplementary Han(1), Han+IVS(2), heart+FE0F(3), flag(4)
        let sample = "e\u{0301}𠮷葛\u{E0100}❤️🇹🇼"
        let script = Script(
            start: sample,
            [
                .move(.right), .expectSelections([.caret(1)]),
                .move(.right), .expectSelections([.caret(2)]),
                .move(.right), .expectSelections([.caret(3)]),
                .move(.right), .expectSelections([.caret(4)]),
                .move(.right), .expectSelections([.caret(5)]),
                .move(.right), .expectSelections([.caret(5)]),
                .move(.left), .expectSelections([.caret(4)]),
                .move(.documentStart), .expectSelections([.caret(0)]),
                .move(.left), .expectSelections([.caret(0)]),
            ]
        )
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    @Test func multiCaretMoveDeduplicatesConvergedCarets() async throws {
        let script = Script(
            start: "abc",
            [
                .select([.caret(1), .caret(3)]),
                .move(.documentStart),
                .expectSelections([.caret(0)]),
            ]
        )
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    @Test func selectionAndUndoStepMismatchesReportStepIndex() async throws {
        let selectionScript = Script(start: "ab", [.move(.right), .expectSelections([.caret(2)])])
        await #expect(
            throws: ScriptMismatch(
                step: 1,
                expected: String(describing: [ScriptSelection.caret(2)]),
                actual: String(describing: [ScriptSelection.caret(1)])
            )
        ) {
            _ = try await run(selectionScript, makeTarget: SimpleTextModel.init)
        }

        let undoScript = Script([.type("a"), .expectUndoSteps(2)])
        await #expect(throws: ScriptMismatch(step: 1, expected: "2", actual: "1")) {
            _ = try await run(undoScript, makeTarget: SimpleTextModel.init)
        }
    }

    // MARK: - SimpleTextModel details

    @Test func simpleTextModelUndoCoalescingAndRedoClearing() async throws {
        let script = Script(
            [
                .undo,
                .redo,
                .expectUndoSteps(0),
                .type("a"),
                .type("b"),
                .expectUndoSteps(1),
                .move(.left),
                .type("x"),
                .expectText("axb"),
                .expectUndoSteps(2),
                .paste("Y"),
                .expectText("axYb"),
                .expectUndoSteps(3),
                .type("z"),
                .expectText("axYzb"),
                .expectUndoSteps(4),
                .undo,
                .expectText("axYb"),
                .expectUndoSteps(3),
                .type("w"),
                .expectText("axYwb"),
                .expectUndoSteps(4),
                .redo,
                .expectText("axYwb"),
            ]
        )
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    @Test func simpleTextModelDeleteBackwardAndMultiSelectionEdits() async throws {
        let script = Script(
            start: "abcd",
            [
                .command("deleteBackward", [:]),
                .expectText("abcd"),
                .expectUndoSteps(0),
                .select([ScriptSelection(anchor: 3, head: 1)]),
                .command("deleteBackward", [:]),
                .expectText("ad"),
                .expectSelections([.caret(1)]),
                .expectUndoSteps(1),
                .undo,
                .expectText("abcd"),
                .expectSelections([ScriptSelection(anchor: 3, head: 1)]),
                // Unsorted and overlapping selections merge cleanly and shift downstream carets.
                .select([
                    ScriptSelection(anchor: 3, head: 4),
                    ScriptSelection(anchor: 0, head: 2),
                    ScriptSelection(anchor: 1, head: 2),
                ]),
                .type("XYZ"),
                .expectText("XYZcXYZ"),
                .expectSelections([.caret(3), .caret(7)]),
            ]
        )
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    @Test func simpleTextModelRejectsUnknownCommand() async {
        let script = Script(start: "a", [.command("unknownCommand", [:])])
        await #expect(throws: (any Error).self) {
            _ = try await run(script, makeTarget: SimpleTextModel.init)
        }
    }

    // MARK: - Reference comparison with NSTextView

    /// Target that always inserts "!" instead of the requested text and leaves the caret at 0.
    private final class WrongTextAndSelectionTarget: ScriptTarget {
        private(set) var text: String
        var undoStepCount: Int { 0 }

        init(_ text: String) { self.text = text }

        func insert(
            _ inserted: String, as input: ScriptInput, selections: [ScriptSelection]
        ) async throws -> [ScriptSelection] {
            text += "!"
            return [.caret(0)]
        }

        func perform(
            _ command: String, arguments: [String: ScriptValue], selections: [ScriptSelection]
        ) async throws -> [ScriptSelection] {
            selections
        }

        func undo(selections: [ScriptSelection]) async throws -> [ScriptSelection] { selections }
        func redo(selections: [ScriptSelection]) async throws -> [ScriptSelection] { selections }
    }

    @Test func differencesFromTextBoxReportsTextBeforeSelections() async throws {
        let script = Script([.type("a")])
        let differences = try await differencesFromTextBox(
            script, makeTarget: WrongTextAndSelectionTarget.init
        )
        #expect(differences.count == 2)
        #expect(differences[0] == TextBoxDifference(step: 0, aspect: .text, textBox: "a", target: "!"))
        #expect(differences[1].step == 0)
        #expect(differences[1].aspect == .selections)
    }

    @Test func differencesFromTextBoxMatchesPasteCommitInputAndAllMoves() async throws {
        let script = Script(
            start: "ab𠮷\n中cd",
            [
                .move(.right),
                .move(.right),
                .move(.right),
                .move(.down),
                .move(.lineStart),
                .move(.lineEnd),
                .move(.up),
                .move(.documentEnd),
                .command("deleteBackward", [:]),
                .undo,
                .move(.documentStart),
                .paste("X"),
                .type("Y"),
                .commitInput("文"),
                .undo,
                .undo,
            ]
        )
        let differences = try await differencesFromTextBox(
            script,
            commands: ["deleteBackward": "deleteBackward:"],
            makeTarget: SimpleTextModel.init
        )
        #expect(differences == [])
    }

    @Test func differencesFromTextBoxHandlesMultipleUndoGroupsAcrossMovesAndRedo() async throws {
        let moveBetweenEdits = Script(
            start: "x",
            [
                .type("a"),
                .move(.right),
                .type("b"),
                .undo,
            ]
        )
        let moveDifferences = try await differencesFromTextBox(
            moveBetweenEdits, makeTarget: SimpleTextModel.init
        )
        #expect(moveDifferences == [])

        let redoThenType = Script(
            [
                .type("a"),
                .undo,
                .redo,
                .type("b"),
                .undo,
            ]
        )
        let redoDifferences = try await differencesFromTextBox(
            redoThenType, makeTarget: SimpleTextModel.init
        )
        #expect(redoDifferences == [])
    }

    /// Inserts CRLF when asked for LF, modeling a spec-defined line-ending exception.
    private final class CRLFNewlineTarget: ScriptTarget {
        private let model: SimpleTextModel

        init(_ text: String) { self.model = SimpleTextModel(text) }
        var text: String { model.text }
        var undoStepCount: Int { model.undoStepCount }

        func insert(
            _ inserted: String, as input: ScriptInput, selections: [ScriptSelection]
        ) async throws -> [ScriptSelection] {
            let rewritten = inserted == "\n" ? "\r\n" : inserted
            return try await model.insert(rewritten, as: input, selections: selections)
        }

        func perform(
            _ command: String, arguments: [String: ScriptValue], selections: [ScriptSelection]
        ) async throws -> [ScriptSelection] {
            try await model.perform(command, arguments: arguments, selections: selections)
        }

        func undo(selections: [ScriptSelection]) async throws -> [ScriptSelection] {
            try await model.undo(selections: selections)
        }

        func redo(selections: [ScriptSelection]) async throws -> [ScriptSelection] {
            try await model.redo(selections: selections)
        }
    }

    @Test func exceptionSyncsTextBoxAndResetsUndoHistoryForLaterSteps() async throws {
        // Step 1 diverges (CRLF vs LF), covered by the exception; steps 2 and 3 continue on synced state.
        let script = Script(
            start: "a\r\nb",
            [
                .move(.documentEnd),
                .type("\n"),
                .paste("z"),
                .undo,
            ]
        )
        let exception = TextBoxException(rule: "FugueText rule 2") { step, textBefore in
            step == .type("\n") && textBefore.contains("\r\n")
        }
        let differences = try await differencesFromTextBox(
            script,
            exceptions: [exception],
            makeTarget: CRLFNewlineTarget.init
        )
        #expect(differences == [])

        // A later uncovered newline still reports a difference after the earlier synced step.
        let laterDivergence = Script(
            start: "a\r\nb",
            [
                .move(.documentEnd),
                .type("\n"),
                .type("\n"),
            ]
        )
        let firstNewlineOnly = TextBoxException(rule: "FugueText rule 2") { step, textBefore in
            step == .type("\n") && textBefore == "a\r\nb"
        }
        let found = try await differencesFromTextBox(
            laterDivergence,
            exceptions: [firstNewlineOnly],
            makeTarget: CRLFNewlineTarget.init
        )
        #expect(found == [TextBoxDifference(step: 2, aspect: .text, textBox: "a\r\nb\r\n\n", target: "a\r\nb\r\n\r\n")])
    }

    @Test func differencesFromTextBoxRejectsAddSelectionEmptySelectionAndBadSelector() async {
        await #expect(throws: (any Error).self) {
            let script = Script(start: "ab", [.addSelection(.caret(1))])
            _ = try await differencesFromTextBox(script, makeTarget: SimpleTextModel.init)
        }
        await #expect(throws: (any Error).self) {
            let script = Script(start: "ab", [.select([])])
            _ = try await differencesFromTextBox(script, makeTarget: SimpleTextModel.init)
        }
        await #expect(throws: (any Error).self) {
            let script = Script(start: "ab", [.command("bogus", [:])])
            _ = try await differencesFromTextBox(
                script, commands: ["bogus": "definitelyNotAnNSTextViewSelector:"], makeTarget: SimpleTextModel.init
            )
        }
    }

    // MARK: - textBoxWord

    @Test func textBoxWordMatchesMacOSWordBoundariesInCharacters() {
        #expect(textBoxWord(in: "", at: 0) == 0..<0)
        #expect(textBoxWord(in: "今天天氣很好", at: 0) == 0..<2)
        #expect(textBoxWord(in: "使用Swift寫", at: 2) == 2..<7)
        #expect(textBoxWord(in: "foo.bar", at: 1) == 0..<7)
        #expect(textBoxWord(in: "foo_bar", at: 1) == 0..<7)
        #expect(textBoxWord(in: "don't", at: 1) == 0..<5)
        // "𠮷" takes 2 UTF-16 code units but 1 Character, so "hello" sits at Character offsets 2..<7.
        #expect(textBoxWord(in: "𠮷 hello", at: 2) == 2..<7)
        // Out-of-bounds positions clamp without trapping.
        #expect(textBoxWord(in: "abc", at: -5) == 0..<3)
    }
}
