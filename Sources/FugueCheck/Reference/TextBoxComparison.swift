// Stub declarations matching Contracts/FugueCheck.swift; every executable body stops with fatalError.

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

public struct TextBoxException: Sendable {
    public let rule: String
    public let covers: @Sendable (_ step: ScriptStep, _ textBefore: String) -> Bool

    public init(rule: String, covers: @escaping @Sendable (_ step: ScriptStep, _ textBefore: String) -> Bool) {
        self.rule = rule
        self.covers = covers
    }
}

@MainActor
public func differencesFromTextBox<Target: ScriptTarget>(
    _ script: Script,
    commands: [String: String] = [:],
    exceptions: [TextBoxException] = [],
    makeTarget: @MainActor (String) -> Target
) async throws -> [TextBoxDifference] { fatalError("Unimplemented") }

@MainActor
public func textBoxWord(in text: String, at position: Int) -> Range<Int> { fatalError("Unimplemented") }
