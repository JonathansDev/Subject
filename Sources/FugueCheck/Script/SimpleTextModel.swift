/// A plain model for FugueCheck's own tests. Typing joins one undo step until the caret is moved, a
/// paste is a step of its own, and its one command is `deleteBackward`.
@MainActor
public final class SimpleTextModel: ScriptTarget {
    private struct Snapshot {
        let text: String
        let selections: [ScriptSelection]
    }

    private enum ModelError: Error {
        case unsupportedCommand(String)
    }

    private var storage: String
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var coalescingCaret: Int?

    public init(_ text: String) {
        self.storage = text
    }

    public var text: String { storage }

    public var undoStepCount: Int { undoStack.count }

    public func insert(
        _ inserted: String, as input: ScriptInput, selections: [ScriptSelection]
    ) async throws -> [ScriptSelection] {
        guard !selections.isEmpty else { return [] }

        let ranges = normalizedRanges(for: selections, length: storage.count)
        let isNoOp = inserted.isEmpty && ranges.allSatisfy(\.isEmpty)
        if isNoOp {
            if input == .paste {
                coalescingCaret = nil
            }
            return ranges.map { .caret($0.lowerBound) }
        }

        let (newText, newSelections) = replacing(ranges, with: inserted)
        let canCoalesce =
            (input == .typing || input == .confirmedInput)
            && isSingleCaretAtCoalescingPoint(selections)
        recordEdit(
            previousSelections: selections,
            newText: newText,
            newSelections: newSelections,
            coalesce: canCoalesce,
            allowFollowingCoalesce: input == .typing || input == .confirmedInput
        )
        return newSelections
    }

    public func perform(
        _ command: String, arguments: [String: ScriptValue], selections: [ScriptSelection]
    ) async throws -> [ScriptSelection] {
        guard command == "deleteBackward" else {
            throw ModelError.unsupportedCommand(command)
        }
        guard !selections.isEmpty else { return [] }

        let length = storage.count
        let deletionRanges = mergedRanges(
            selections.map { selection in
                let lower = max(0, min(min(selection.anchor, selection.head), length))
                let upper = max(0, min(max(selection.anchor, selection.head), length))
                if lower < upper {
                    return lower..<upper
                }
                return lower > 0 ? (lower - 1)..<lower : 0..<0
            }
        )

        let (newText, newSelections) = replacing(deletionRanges, with: "")
        guard newText != storage else {
            return newSelections
        }

        let canCoalesce = isSingleCaretAtCoalescingPoint(selections)
        recordEdit(
            previousSelections: selections,
            newText: newText,
            newSelections: newSelections,
            coalesce: canCoalesce,
            allowFollowingCoalesce: true
        )
        return newSelections
    }

    public func undo(selections: [ScriptSelection]) async throws -> [ScriptSelection] {
        coalescingCaret = nil
        guard let previous = undoStack.popLast() else {
            return selections
        }
        redoStack.append(Snapshot(text: storage, selections: selections))
        storage = previous.text
        return previous.selections
    }

    public func redo(selections: [ScriptSelection]) async throws -> [ScriptSelection] {
        coalescingCaret = nil
        guard let next = redoStack.popLast() else {
            return selections
        }
        undoStack.append(Snapshot(text: storage, selections: selections))
        storage = next.text
        return next.selections
    }

    private func isSingleCaretAtCoalescingPoint(_ selections: [ScriptSelection]) -> Bool {
        guard selections.count == 1,
            let only = selections.first,
            only.anchor == only.head,
            let expected = coalescingCaret,
            only.head == expected,
            !undoStack.isEmpty
        else {
            return false
        }
        return true
    }

    private func recordEdit(
        previousSelections: [ScriptSelection],
        newText: String,
        newSelections: [ScriptSelection],
        coalesce: Bool,
        allowFollowingCoalesce: Bool
    ) {
        if !coalesce {
            undoStack.append(Snapshot(text: storage, selections: previousSelections))
        }
        redoStack.removeAll()
        storage = newText
        if allowFollowingCoalesce,
            newSelections.count == 1,
            let only = newSelections.first,
            only.anchor == only.head
        {
            coalescingCaret = only.head
        } else {
            coalescingCaret = nil
        }
    }

    private func normalizedRanges(for selections: [ScriptSelection], length: Int) -> [Range<Int>] {
        let clamped = selections.map { selection -> Range<Int> in
            let lower = max(0, min(min(selection.anchor, selection.head), length))
            let upper = max(0, min(max(selection.anchor, selection.head), length))
            return lower..<upper
        }
        return mergedRanges(clamped)
    }

    private func mergedRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
        let sorted = ranges.sorted { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound {
                return lhs.lowerBound < rhs.lowerBound
            }
            return lhs.upperBound < rhs.upperBound
        }

        var merged: [Range<Int>] = []
        for range in sorted {
            if let last = merged.last {
                let overlaps =
                    range.lowerBound < last.upperBound
                    || (last.isEmpty && range.isEmpty && range.lowerBound == last.lowerBound)
                if overlaps {
                    merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                    continue
                }
            }
            merged.append(range)
        }
        return merged
    }

    private func replacing(_ ranges: [Range<Int>], with replacement: String) -> (String, [ScriptSelection]) {
        let characters = Array(storage)
        var result = ""
        var cursor = 0
        var newSelections: [ScriptSelection] = []

        for range in ranges {
            result.append(contentsOf: characters[cursor..<range.lowerBound])
            result.append(replacement)
            newSelections.append(.caret(result.count))
            cursor = range.upperBound
        }
        result.append(contentsOf: characters[cursor..<characters.count])

        return (result, newSelections)
    }
}
