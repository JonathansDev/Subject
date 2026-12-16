import AppKit

public struct TextBoxDifference: Hashable, Sendable {
    public enum Aspect: String, Hashable, Sendable { case text, selections }
    public let step: Int
    public let aspect: Aspect
    public let textBox: String
    public let target: String

    public init(step: Int, aspect: Aspect, textBox: String, target: String) {
        self.step = step
        self.aspect = aspect
        self.textBox = textBox
        self.target = target
    }
}

/// A difference a part spec asks for. After a step it covers, the text box takes over the target's
/// text and selections and starts a new undo history, so later steps are still compared.
public struct TextBoxException: Sendable {
    /// The spec and rule that ask for it, such as "FugueText rule 2".
    public let rule: String
    public let covers: @Sendable (_ step: ScriptStep, _ textBefore: String) -> Bool

    public init(rule: String, covers: @escaping @Sendable (_ step: ScriptStep, _ textBefore: String) -> Bool) {
        self.rule = rule
        self.covers = covers
    }
}

/// Run one script on an in-memory `NSTextView` and on the target, comparing text and selections
/// after every step, the text first. `commands` names the text box's action for each command in the
/// script, such as `["FugueText.deleteBackward": "deleteBackward:"]`. Throws for a step the text
/// box cannot do (several carets, a command with no action).
@MainActor
public func differencesFromTextBox<Target: ScriptTarget>(
    _ script: Script,
    commands: [String: String] = [:],
    exceptions: [TextBoxException] = [],
    makeTarget: @MainActor (String) -> Target
) async throws -> [TextBoxDifference] {
    let target = makeTarget(script.start)
    var targetState = ScriptSelectionState()
    let textBox = TextBoxDriver(start: script.start)
    var differences: [TextBoxDifference] = []

    for (index, step) in script.steps.enumerated() {
        let textBefore = target.text
        try textBox.validate(step, commands: commands)
        try await targetState.apply(step, to: target, checkExpectationsAt: nil)
        try textBox.apply(step, commands: commands)

        if exceptions.contains(where: { $0.covers(step, textBefore) }) {
            try textBox.sync(text: target.text, selections: targetState.selections)
            continue
        }

        let boxText = textBox.text
        let targetText = target.text
        if boxText != targetText {
            differences.append(
                TextBoxDifference(step: index, aspect: .text, textBox: boxText, target: targetText)
            )
        }

        let boxSelections = textBox.selections
        let targetSelections = targetState.selections
        if boxSelections != targetSelections {
            differences.append(
                TextBoxDifference(
                    step: index,
                    aspect: .selections,
                    textBox: String(describing: boxSelections),
                    target: String(describing: targetSelections)
                )
            )
        }
    }

    return differences
}

/// The word macOS's text box selects at a position, in characters.
@MainActor
public func textBoxWord(in text: String, at position: Int) -> Range<Int> {
    let textView = makeReferenceTextView(text: text)
    let clampedPosition = max(0, min(position, text.count))
    let utf16Position = UTF16CharacterBridge.utf16Offset(forCharacterOffset: clampedPosition, in: text)
    let wordRange = textView.selectionRange(
        forProposedRange: NSRange(location: utf16Position, length: 0),
        granularity: .selectByWord
    )
    guard wordRange.location != NSNotFound else {
        return clampedPosition..<clampedPosition
    }
    return UTF16CharacterBridge.characterRange(for: wordRange, in: text)
}

// MARK: - Internal helpers

internal enum TextBoxComparisonError: Error, Equatable, CustomStringConvertible {
    case unsupportedSelectionCount(Int)
    case multipleSelectionsNotSupported
    case unsupportedCommand(String)

    var description: String {
        switch self {
        case .unsupportedSelectionCount(let count):
            "NSTextView requires exactly one selection, got \(count)"
        case .multipleSelectionsNotSupported:
            "NSTextView does not support multiple selections"
        case .unsupportedCommand(let command):
            "No NSTextView action is mapped for command \(command)"
        }
    }
}

/// Converts between UTF-16 `NSRange` offsets used by AppKit and Swift `Character` (grapheme) offsets.
internal enum UTF16CharacterBridge {
    static func utf16Offset(forCharacterOffset offset: Int, in string: String) -> Int {
        let clamped = max(0, min(offset, string.count))
        let index = string.index(string.startIndex, offsetBy: clamped)
        return index.utf16Offset(in: string)
    }

    static func utf16Range(for selection: ScriptSelection, in string: String) -> NSRange {
        let lower = min(selection.anchor, selection.head)
        let upper = max(selection.anchor, selection.head)
        let start = utf16Offset(forCharacterOffset: lower, in: string)
        let end = utf16Offset(forCharacterOffset: upper, in: string)
        return NSRange(location: start, length: end - start)
    }

    /// Snaps a UTF-16 offset to the start of its containing `Character` cluster.
    static func characterOffset(forUTF16Offset utf16Offset: Int, in string: String) -> Int {
        let clamped = max(0, min(utf16Offset, string.utf16.count))
        var charOffset = 0
        var index = string.startIndex
        while index < string.endIndex {
            let currentUTF16 = index.utf16Offset(in: string)
            if currentUTF16 >= clamped {
                return charOffset
            }
            let next = string.index(after: index)
            if clamped < next.utf16Offset(in: string) {
                return charOffset
            }
            index = next
            charOffset += 1
        }
        return charOffset
    }

    /// Snaps a UTF-16 range upper bound to the end of any partially covered `Character` cluster.
    static func characterUpperBound(forUTF16Offset utf16Offset: Int, in string: String) -> Int {
        let clamped = max(0, min(utf16Offset, string.utf16.count))
        var charOffset = 0
        var index = string.startIndex
        while index < string.endIndex {
            let currentUTF16 = index.utf16Offset(in: string)
            if currentUTF16 >= clamped {
                return charOffset
            }
            let next = string.index(after: index)
            if clamped < next.utf16Offset(in: string) {
                return charOffset + 1
            }
            index = next
            charOffset += 1
        }
        return charOffset
    }

    static func characterRange(for range: NSRange, in string: String) -> Range<Int> {
        let start = characterOffset(forUTF16Offset: range.location, in: string)
        if range.length == 0 {
            return start..<start
        }
        let end = characterUpperBound(forUTF16Offset: range.location + range.length, in: string)
        return start..<max(start, end)
    }
}

@MainActor
private func makeReferenceTextView(text: String) -> NSTextView {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 10_000, height: 10_000))
    textView.isEditable = true
    textView.isSelectable = true
    textView.isRichText = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isAutomaticLinkDetectionEnabled = false
    textView.isAutomaticDataDetectionEnabled = false
    textView.smartInsertDeleteEnabled = false
    textView.usesFindBar = false
    textView.string = text
    return textView
}

/// Provides a dedicated `UndoManager` to an in-memory `NSTextView` that has no window.
@MainActor
private final class TextBoxUndoDelegate: NSObject, NSTextViewDelegate {
    let undoManager: UndoManager

    init(undoManager: UndoManager) {
        self.undoManager = undoManager
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }
}

@MainActor
private final class TextBoxDriver {
    private let textView: NSTextView
    private let undoManager: UndoManager
    private let undoDelegate: TextBoxUndoDelegate
    private var selectionIsBackward = false
    private var preferredColumn: Int?

    init(start: String) {
        let manager = UndoManager()
        manager.levelsOfUndo = 0
        let delegate = TextBoxUndoDelegate(undoManager: manager)
        let view = makeReferenceTextView(text: "")
        view.delegate = delegate

        manager.disableUndoRegistration()
        view.string = start
        view.setSelectedRange(NSRange(location: 0, length: 0))
        manager.enableUndoRegistration()
        manager.removeAllActions()

        self.textView = view
        self.undoManager = manager
        self.undoDelegate = delegate
    }

    var text: String { textView.string }

    var selections: [ScriptSelection] {
        let nsRange = textView.selectedRange()
        let range = UTF16CharacterBridge.characterRange(for: nsRange, in: textView.string)
        if range.isEmpty {
            return [.caret(range.lowerBound)]
        }
        if selectionIsBackward {
            return [ScriptSelection(anchor: range.upperBound, head: range.lowerBound)]
        }
        return [ScriptSelection(anchor: range.lowerBound, head: range.upperBound)]
    }

    func validate(_ step: ScriptStep, commands: [String: String]) throws {
        switch step {
        case .select(let newSelections):
            guard newSelections.count == 1 else {
                throw TextBoxComparisonError.unsupportedSelectionCount(newSelections.count)
            }
        case .addSelection:
            throw TextBoxComparisonError.multipleSelectionsNotSupported
        case .command(let name, _):
            _ = try selector(for: name, commands: commands)
        default:
            break
        }
    }

    func apply(_ step: ScriptStep, commands: [String: String]) throws {
        switch step {
        case .type(let inserted), .commitInput(let inserted):
            textView.insertText(inserted, replacementRange: NSRange(location: NSNotFound, length: 0))
            finishEventCycle()
            selectionIsBackward = false
            preferredColumn = nil
        case .paste(let inserted):
            textView.breakUndoCoalescing()
            finishEventCycle()
            let range = textView.selectedRange()
            if !inserted.isEmpty || range.length > 0 {
                if textView.shouldChangeText(in: range, replacementString: inserted) {
                    textView.replaceCharacters(in: range, with: inserted)
                    textView.didChangeText()
                }
            }
            textView.breakUndoCoalescing()
            finishEventCycle()
            selectionIsBackward = false
            preferredColumn = nil
        case .move(let direction):
            applyMove(direction)
            finishEventCycle()
        case .select(let newSelections):
            guard newSelections.count == 1, let selection = newSelections.first else {
                throw TextBoxComparisonError.unsupportedSelectionCount(newSelections.count)
            }
            textView.breakUndoCoalescing()
            finishEventCycle()
            let nsRange = UTF16CharacterBridge.utf16Range(for: selection, in: textView.string)
            textView.setSelectedRange(nsRange)
            selectionIsBackward = selection.anchor > selection.head
            preferredColumn = nil
        case .addSelection:
            throw TextBoxComparisonError.multipleSelectionsNotSupported
        case .command(let name, _):
            let action = try selector(for: name, commands: commands)
            textView.doCommand(by: action)
            finishEventCycle()
            selectionIsBackward = false
            preferredColumn = nil
        case .undo:
            textView.breakUndoCoalescing()
            finishEventCycle()
            if undoManager.canUndo {
                undoManager.undo()
                finishEventCycle()
            }
            selectionIsBackward = false
            preferredColumn = nil
        case .redo:
            textView.breakUndoCoalescing()
            finishEventCycle()
            if undoManager.canRedo {
                undoManager.redo()
                finishEventCycle()
            }
            selectionIsBackward = false
            preferredColumn = nil
        case .expectText, .expectSelections, .expectUndoSteps:
            break
        }
    }

    func sync(text: String, selections: [ScriptSelection]) throws {
        guard selections.count == 1, let selection = selections.first else {
            throw TextBoxComparisonError.unsupportedSelectionCount(selections.count)
        }
        textView.breakUndoCoalescing()
        finishEventCycle()
        undoManager.disableUndoRegistration()
        textView.string = text
        let nsRange = UTF16CharacterBridge.utf16Range(for: selection, in: text)
        textView.setSelectedRange(nsRange)
        undoManager.enableUndoRegistration()
        undoManager.removeAllActions()
        selectionIsBackward = selection.anchor > selection.head
        preferredColumn = nil
    }

    private func selector(for command: String, commands: [String: String]) throws -> Selector {
        guard let actionName = commands[command], !actionName.isEmpty else {
            throw TextBoxComparisonError.unsupportedCommand(command)
        }
        let action = NSSelectorFromString(actionName)
        guard textView.responds(to: action) else {
            throw TextBoxComparisonError.unsupportedCommand(command)
        }
        return action
    }

    private func finishEventCycle() {
        if undoManager.groupingLevel > 0 {
            _ = RunLoop.current.run(mode: .default, before: .distantPast)
        }
        while undoManager.groupingLevel > 0 {
            undoManager.endUndoGrouping()
        }
    }

    private func applyMove(_ direction: CaretMove) {
        switch direction {
        case .left:
            textView.moveLeft(nil)
            selectionIsBackward = false
            preferredColumn = nil
        case .right:
            textView.moveRight(nil)
            selectionIsBackward = false
            preferredColumn = nil
        case .lineStart:
            textView.moveToBeginningOfParagraph(nil)
            selectionIsBackward = false
            preferredColumn = nil
        case .lineEnd:
            textView.moveToEndOfParagraph(nil)
            selectionIsBackward = false
            preferredColumn = nil
        case .documentStart:
            textView.moveToBeginningOfDocument(nil)
            selectionIsBackward = false
            preferredColumn = nil
        case .documentEnd:
            textView.moveToEndOfDocument(nil)
            selectionIsBackward = false
            preferredColumn = nil
        case .up, .down:
            guard let current = selections.first else { return }
            let moved = LogicalLineLayout.moved(
                current, by: direction, preferredColumn: preferredColumn, in: textView.string
            )
            textView.breakUndoCoalescing()
            let nsRange = UTF16CharacterBridge.utf16Range(for: moved.selection, in: textView.string)
            textView.setSelectedRange(nsRange)
            selectionIsBackward = false
            preferredColumn = moved.preferredColumn
        }
    }
}
