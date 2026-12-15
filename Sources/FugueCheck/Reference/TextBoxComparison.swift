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
/// after every step, the text first. `commands` names the text box's action for each command in the script, such as
/// `["FugueText.deleteBackward": "deleteBackward:"]`. Throws for a step the text box cannot do
/// (several carets, a command with no action).
@MainActor
public func differencesFromTextBox<Target: ScriptTarget>(
    _ script: Script,
    commands: [String: String] = [:],
    exceptions: [TextBoxException] = [],
    makeTarget: @MainActor (String) -> Target
) async throws -> [TextBoxDifference] { fatalError("Unimplemented") }

/// The word macOS's text box selects at a position, in characters.
@MainActor
public func textBoxWord(in text: String, at position: Int) -> Range<Int> { fatalError("Unimplemented") }
