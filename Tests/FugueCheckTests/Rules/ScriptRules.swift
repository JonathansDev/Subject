import FugueCheck
import Testing

@MainActor
@Suite struct ScriptRules {
    // MARK: Rule 5

    private let everyStep = Script(
        start: "ab\ncd",
        [
            .move(.documentEnd),
            .type("e"),
            .commitInput("中"),
            .expectText("ab\ncde中"),
            .expectUndoSteps(1),
            .move(.lineStart),
            .expectSelections([.caret(3)]),
            .move(.up),
            .paste("X"),
            .expectText("Xab\ncde中"),
            .expectUndoSteps(2),
            .select([ScriptSelection(anchor: 1, head: 2)]),
            .addSelection(ScriptSelection(anchor: 4, head: 5)),
            .type("-"),
            .expectText("X-b\n-de中"),
            .expectSelections([.caret(2), .caret(5)]),
            .undo,
            .expectText("Xab\ncde中"),
            .redo,
            .expectText("X-b\n-de中"),
            .select([.caret(1)]),
            .command("deleteBackward", [:]),
        ])

    @Test func fugueCheckR5AScriptDrivesEveryKindOfStep() async throws {
        let outcome = try await run(everyStep, makeTarget: SimpleTextModel.init)
        #expect(outcome == ScriptOutcome(text: "-b\n-de中", selections: [.caret(0)], undoSteps: 4))
    }

    @Test func fugueCheckR5AScriptReadBackFromItsFileIsTheSame() async throws {
        let copy = try Script(decoding: everyStep.encoded())
        #expect(copy == everyStep)
        let outcome = try await run(copy, makeTarget: SimpleTextModel.init)
        #expect(outcome.text == "-b\n-de中")
    }

    @Test func fugueCheckR5AnExpectationNotMetNamesItsStep() async throws {
        let script = Script([.type("a"), .expectText("a"), .expectText("b")])
        await #expect(throws: ScriptMismatch(step: 2, expected: "b", actual: "a")) {
            _ = try await run(script, makeTarget: SimpleTextModel.init)
        }
    }

    @Test func fugueCheckR5MovingGoesByCharacterAndLogicalLine() async throws {
        let script = Script(
            start: "a👨‍👩‍👧\r\nlonger\nb",
            [
                .move(.right), .expectSelections([.caret(1)]),
                .move(.right), .expectSelections([.caret(2)]),
                .move(.right), .expectSelections([.caret(3)]),
                .move(.left), .expectSelections([.caret(2)]),
                .move(.down), .expectSelections([.caret(5)]),
                .move(.lineEnd), .expectSelections([.caret(9)]),
                .move(.down), .expectSelections([.caret(11)]),
                .move(.documentStart), .expectSelections([.caret(0)]),
            ])
        _ = try await run(script, makeTarget: SimpleTextModel.init)
    }

    // MARK: Rule 14

    /// Breaks the undo step at a line break, which macOS's text box does not.
    private final class BreaksAtNewline: ScriptTarget {
        private let model: SimpleTextModel

        init(_ text: String) { model = SimpleTextModel(text) }
        var text: String { model.text }
        var undoStepCount: Int { model.undoStepCount }

        func insert(
            _ text: String, as input: ScriptInput, selections: [ScriptSelection]
        ) async throws -> [ScriptSelection] {
            let breaks = text.contains("\n")
            return try await model.insert(text, as: breaks ? .paste : input, selections: selections)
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

    private let newlineScript = Script([.type("a"), .type("\n"), .type("b"), .undo])

    @Test func fugueCheckR14TheSameScriptRunsOnBothWithoutDifferences() async throws {
        let differences = try await differencesFromTextBox(newlineScript, makeTarget: SimpleTextModel.init)
        #expect(differences == [])
    }

    @Test func fugueCheckR14ADifferentUndoStepIsFound() async throws {
        let differences = try await differencesFromTextBox(newlineScript, makeTarget: BreaksAtNewline.init)
        let first = try #require(differences.first)
        #expect(first.step == 3)
        #expect(first.aspect == .text)
        #expect(first.textBox == "")
        #expect(first.target == "a\n")
    }

    @Test func fugueCheckR14AListedExceptionIsNotADifference() async throws {
        let exception = TextBoxException(rule: "Sample rule 9") { step, _ in step == .undo }
        let differences = try await differencesFromTextBox(
            newlineScript, exceptions: [exception], makeTarget: BreaksAtNewline.init
        )
        #expect(differences == [])
    }

    @Test func fugueCheckR14AnExceptionCoversOnlyItsOwnSteps() async throws {
        let exception = TextBoxException(rule: "Sample rule 9") { step, _ in step == .redo }
        let differences = try await differencesFromTextBox(
            newlineScript, exceptions: [exception], makeTarget: BreaksAtNewline.init
        )
        #expect(differences.contains { $0.step == 3 })
    }

    @Test func fugueCheckR14CommandsGoToTheTextBoxesOwnActions() async throws {
        let script = Script(start: "ab", [.move(.documentEnd), .command("deleteBackward", [:]), .undo])
        let differences = try await differencesFromTextBox(
            script, commands: ["deleteBackward": "deleteBackward:"], makeTarget: SimpleTextModel.init
        )
        #expect(differences == [])
    }

    @Test func fugueCheckR14AStepTheTextBoxCannotDoIsRefused() async {
        let severalCarets = Script(start: "ab", [.select([.caret(0), .caret(1)]), .type("x")])
        await #expect(throws: (any Error).self) {
            _ = try await differencesFromTextBox(severalCarets, makeTarget: SimpleTextModel.init)
        }
        let unknownAction = Script(start: "ab", [.command("deleteBackward", [:])])
        await #expect(throws: (any Error).self) {
            _ = try await differencesFromTextBox(unknownAction, makeTarget: SimpleTextModel.init)
        }
    }
}
