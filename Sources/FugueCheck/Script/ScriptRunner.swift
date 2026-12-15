public enum ScriptInput: Hashable, Sendable {
    case typing, paste, confirmedInput
}

/// The module under test. The script holds the selections, so every call brings them and takes the
/// moved ones back.
@MainActor
public protocol ScriptTarget: AnyObject {
    var text: String { get }
    var undoStepCount: Int { get }
    func insert(_ text: String, as input: ScriptInput, selections: [ScriptSelection]) async throws -> [ScriptSelection]
    func perform(
        _ command: String, arguments: [String: ScriptValue], selections: [ScriptSelection]
    ) async throws -> [ScriptSelection]
    func undo(selections: [ScriptSelection]) async throws -> [ScriptSelection]
    func redo(selections: [ScriptSelection]) async throws -> [ScriptSelection]
}

public struct ScriptOutcome: Hashable, Sendable {
    public var text: String
    public var selections: [ScriptSelection]
    public var undoSteps: Int

    public init(text: String, selections: [ScriptSelection], undoSteps: Int) {
        self.text = text
        self.selections = selections
        self.undoSteps = undoSteps
    }
}

/// A step whose expectation was not met. `step` counts from 0.
public struct ScriptMismatch: Error, Hashable, Sendable {
    public let step: Int
    public let expected: String
    public let actual: String

    public init(step: Int, expected: String, actual: String) {
        self.step = step
        self.expected = expected
        self.actual = actual
    }
}

/// Runs from one caret at position 0. Throws `ScriptMismatch` at the first expectation not met.
@MainActor
public func run<Target: ScriptTarget>(
    _ script: Script, makeTarget: @MainActor (String) -> Target
) async throws -> ScriptOutcome {
    let target = makeTarget(script.start)
    var state = ScriptSelectionState()

    for (index, step) in script.steps.enumerated() {
        try await state.apply(step, to: target, checkExpectationsAt: index)
    }

    return ScriptOutcome(
        text: target.text,
        selections: state.selections,
        undoSteps: target.undoStepCount
    )
}

// MARK: - Internal selection movement and step execution

internal struct LogicalLine {
    let start: Int
    let end: Int

    var length: Int { end - start }
}

internal enum LogicalLineLayout {
    static func isLineBreak(_ character: Character) -> Bool {
        character == "\n" || character == "\r" || character == "\r\n"
    }

    /// Splits `text` into logical lines in `Character` (grapheme) offsets.
    /// Every line's `end` sits right before its line break (or at `text.count` for the last line).
    static func lines(in text: String) -> [LogicalLine] {
        var result: [LogicalLine] = []
        var lineStart = 0
        var offset = 0
        for character in text {
            if isLineBreak(character) {
                result.append(LogicalLine(start: lineStart, end: offset))
                lineStart = offset + 1
            }
            offset += 1
        }
        result.append(LogicalLine(start: lineStart, end: offset))
        return result
    }

    static func lineIndex(for position: Int, in lines: [LogicalLine]) -> Int {
        for (index, line) in lines.enumerated() where position >= line.start && position <= line.end {
            return index
        }
        return max(0, lines.count - 1)
    }

    static func moved(
        _ selection: ScriptSelection,
        by direction: CaretMove,
        preferredColumn: Int?,
        in text: String
    ) -> (selection: ScriptSelection, preferredColumn: Int?) {
        let length = text.count
        let lower = max(0, min(min(selection.anchor, selection.head), length))
        let upper = max(0, min(max(selection.anchor, selection.head), length))
        let isCaret = lower == upper

        switch direction {
        case .left:
            let position = isCaret ? max(0, lower - 1) : lower
            return (.caret(position), nil)
        case .right:
            let position = isCaret ? min(length, upper + 1) : upper
            return (.caret(position), nil)
        case .documentStart:
            return (.caret(0), nil)
        case .documentEnd:
            return (.caret(length), nil)
        case .lineStart:
            let allLines = lines(in: text)
            let line = allLines[lineIndex(for: lower, in: allLines)]
            return (.caret(line.start), nil)
        case .lineEnd:
            let allLines = lines(in: text)
            let line = allLines[lineIndex(for: upper, in: allLines)]
            return (.caret(line.end), nil)
        case .up:
            let allLines = lines(in: text)
            let index = lineIndex(for: lower, in: allLines)
            let currentLine = allLines[index]
            let column = preferredColumn ?? (lower - currentLine.start)
            if index == 0 {
                return (.caret(0), 0)
            }
            let targetLine = allLines[index - 1]
            let newPosition = targetLine.start + min(column, targetLine.length)
            return (.caret(newPosition), column)
        case .down:
            let allLines = lines(in: text)
            let index = lineIndex(for: upper, in: allLines)
            let currentLine = allLines[index]
            let column = preferredColumn ?? (upper - currentLine.start)
            if index == allLines.count - 1 {
                return (.caret(length), allLines[index].length)
            }
            let targetLine = allLines[index + 1]
            let newPosition = targetLine.start + min(column, targetLine.length)
            return (.caret(newPosition), column)
        }
    }
}

/// Holds script-owned selections and sticky vertical columns across steps.
@MainActor
internal struct ScriptSelectionState {
    var selections: [ScriptSelection] = [.caret(0)]
    var preferredColumns: [Int?] = [nil]

    mutating func resetPreferredColumns() {
        preferredColumns = Array(repeating: nil, count: selections.count)
    }

    mutating func apply<Target: ScriptTarget>(
        _ step: ScriptStep,
        to target: Target,
        checkExpectationsAt stepIndex: Int?
    ) async throws {
        switch step {
        case .type(let inserted):
            selections = try await target.insert(inserted, as: .typing, selections: selections)
            resetPreferredColumns()
        case .paste(let inserted):
            selections = try await target.insert(inserted, as: .paste, selections: selections)
            resetPreferredColumns()
        case .commitInput(let inserted):
            selections = try await target.insert(inserted, as: .confirmedInput, selections: selections)
            resetPreferredColumns()
        case .move(let direction):
            applyMove(direction, in: target.text)
        case .select(let newSelections):
            selections = newSelections
            resetPreferredColumns()
        case .addSelection(let selection):
            selections.append(selection)
            resetPreferredColumns()
        case .command(let name, let arguments):
            selections = try await target.perform(name, arguments: arguments, selections: selections)
            resetPreferredColumns()
        case .undo:
            selections = try await target.undo(selections: selections)
            resetPreferredColumns()
        case .redo:
            selections = try await target.redo(selections: selections)
            resetPreferredColumns()
        case .expectText(let expected):
            if let stepIndex, target.text != expected {
                throw ScriptMismatch(step: stepIndex, expected: expected, actual: target.text)
            }
        case .expectSelections(let expected):
            if let stepIndex, selections != expected {
                throw ScriptMismatch(
                    step: stepIndex,
                    expected: String(describing: expected),
                    actual: String(describing: selections)
                )
            }
        case .expectUndoSteps(let expected):
            if let stepIndex, target.undoStepCount != expected {
                throw ScriptMismatch(
                    step: stepIndex,
                    expected: String(expected),
                    actual: String(target.undoStepCount)
                )
            }
        }
    }

    private mutating func applyMove(_ direction: CaretMove, in text: String) {
        var nextSelections: [ScriptSelection] = []
        var nextColumns: [Int?] = []

        for index in selections.indices {
            let preferred = index < preferredColumns.count ? preferredColumns[index] : nil
            let moved = LogicalLineLayout.moved(
                selections[index], by: direction, preferredColumn: preferred, in: text
            )
            if !nextSelections.contains(moved.selection) {
                nextSelections.append(moved.selection)
                nextColumns.append(moved.preferredColumn)
            }
        }

        selections = nextSelections
        preferredColumns = nextColumns
    }
}
