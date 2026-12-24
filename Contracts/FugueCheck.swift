// What FugueCheck offers to tests. Declarations only: the rule tests compile against this file, and
// the module must offer the same names with the behaviour the comments and the spec describe.

import Foundation

private func contractOnly() -> Never { fatalError("This is a contract, not the module.") }

// MARK: Seeds and random input

/// SplitMix64, so one seed gives the same numbers on every machine.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    public init(seed: UInt64) { contractOnly() }
    public mutating func next() -> UInt64 { contractOnly() }
}

public enum CheckTier: String, Sendable, CaseIterable {
    case push, merge, step, phase

    /// The tier the variable `FUGUE_TIER` names in `environment`; push when the variable is absent. CI
    /// refuses any other value before a test runs.
    public init(environment: [String: String]) { contractOnly() }

    /// The tier this process runs in: `CheckTier(environment: ProcessInfo.processInfo.environment)`.
    /// Property tests take their seeds from it, as `@Test(arguments: seeds(for: .current))`.
    public static var current: CheckTier { contractOnly() }
}

public enum SeedUse: Sendable, CaseIterable {
    case property
    /// A test that compares a module with a simple reference model at every step.
    case reference
}

/// The seeds a test runs with.
///
/// `push` is 1 to 64 and `merge` 1 to 256, whatever the environment says. `step` has 512 for a property and
/// 5,120 for a reference, `phase` 51,200 for both. Those follow from the base seed and from where the test
/// stands: they are the first numbers of `SeededGenerator(seed: base ^ place)`, where `base` is the variable
/// `FUGUE_BASE_SEED` (0 when absent) and `place` the 64-bit FNV-1a hash of the UTF-8 bytes of
/// `<fileID>:<line>`. In `phase`, `FUGUE_SEED_RANGE` (`<first>-<last>`, counted from 0, both included) keeps
/// only that part of the list, so several Macs can share it. A variable that is not in its form stops the
/// program with a message, because a run with other seeds than it reports cannot be repeated.
public func seeds(
    for tier: CheckTier, use: SeedUse = .property,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    fileID: String = #fileID, line: Int = #line
) -> [UInt64] { contractOnly() }

/// Every size limit of the generators and of shrinking, in one place.
public struct GeneratorLimits: Sendable, Equatable {
    /// Characters in an ordinary text.
    public var textCharacters: Int
    /// Characters in a large one: an extremely long line, or more than 10,000 lines.
    public var largeCharacters: Int
    /// The share of large texts, between 0 and 1.
    public var largeShare: Double
    public var shrinkSteps: Int

    public init(textCharacters: Int, largeCharacters: Int, largeShare: Double, shrinkSteps: Int) {
        self.textCharacters = textCharacters
        self.largeCharacters = largeCharacters
        self.largeShare = largeShare
        self.shrinkSteps = shrinkSteps
    }

    public static var standard: GeneratorLimits { contractOnly() }
}

public struct TextGenerator: Sendable {
    public init(limits: GeneratorLimits = .standard, includesRightToLeft: Bool = false) { contractOnly() }
    public func text(using generator: inout SeededGenerator) -> String { contractOnly() }
}

public enum EditAuthor: Hashable, Sendable, Codable {
    case user
    case agent(String)
    case tool(String)
}

/// An edit described without any Fugue type. Positions count characters (graphemes).
public enum AbstractEdit: Hashable, Sendable, Codable {
    /// Every range gets the same text. Ranges are in order and do not overlap.
    case replace([Range<Int>], with: String, author: EditAuthor, undoneBy: EditAuthor)
    case undo(EditAuthor)
    case redo(EditAuthor)

    /// The same edit with every position beyond `length` moved to `length`.
    public func clamped(toLength length: Int) -> AbstractEdit { contractOnly() }
}

public struct EditGenerator: Sendable {
    public init(limits: GeneratorLimits = .standard) { contractOnly() }
    /// Positions may lie beyond the text once earlier edits have run; clamp each before using it.
    public func edits(count: Int, textLength: Int, using generator: inout SeededGenerator) -> [AbstractEdit] {
        contractOnly()
    }
}

// MARK: Property checks and shrinking

public struct PropertyFailure<Input: Sendable>: Error, Sendable {
    public let seed: UInt64
    /// The shortest input found that still fails.
    public let input: Input
    /// True when shrinking stopped at its step limit.
    public let reachedShrinkLimit: Bool
    /// Names the seed and the input as a Swift literal (`String(reflecting:)`), and contains
    /// "not fully shrunk" when the step limit was reached.
    public let message: String

    public init(seed: UInt64, input: Input, reachedShrinkLimit: Bool, message: String) {
        self.seed = seed
        self.input = input
        self.reachedShrinkLimit = reachedShrinkLimit
        self.message = message
    }
}

/// Run `holds` on one input per seed. Returns nil when it held for all of them, otherwise the first
/// failure, shrunk. `shrink` lists smaller versions of an input, the smallest first.
public func firstFailure<Input: Sendable>(
    seeds: [UInt64],
    shrinkSteps: Int = GeneratorLimits.standard.shrinkSteps,
    generate: (inout SeededGenerator) -> Input,
    shrink: (Input) -> [Input],
    holds: (Input) throws -> Bool
) -> PropertyFailure<Input>? { contractOnly() }

public func shrunkTexts(_ text: String) -> [String] { contractOnly() }
/// Leaves out steps, then shortens the text of the ones that stay.
public func shrunkEdits(_ edits: [AbstractEdit]) -> [[AbstractEdit]] { contractOnly() }

// MARK: Typing scripts

/// A selection the script holds, in characters. `anchor == head` is a caret.
public struct ScriptSelection: Hashable, Sendable, Codable {
    public var anchor: Int
    public var head: Int

    public init(anchor: Int, head: Int) {
        self.anchor = anchor
        self.head = head
    }

    public static func caret(_ position: Int) -> ScriptSelection {
        ScriptSelection(anchor: position, head: position)
    }
}

public enum ScriptValue: Hashable, Sendable, Codable {
    case text(String)
    case integer(Int)
    case boolean(Bool)
    case choice(String)
    case position(Int)
    case range(Range<Int>)
}

/// Moves by character or by logical line; up and down keep the column where the line is long enough.
public enum CaretMove: String, Hashable, Sendable, Codable, CaseIterable {
    case left, right, up, down, lineStart, lineEnd, documentStart, documentEnd
}

public enum ScriptStep: Hashable, Sendable, Codable {
    case type(String)
    case paste(String)
    /// Text an input method has confirmed.
    case commitInput(String)
    case move(CaretMove)
    case select([ScriptSelection])
    case addSelection(ScriptSelection)
    case command(String, [String: ScriptValue])
    case undo
    case redo
    case expectText(String)
    case expectSelections([ScriptSelection])
    case expectUndoSteps(Int)
}

public struct Script: Hashable, Sendable, Codable {
    public var start: String
    public var steps: [ScriptStep]

    public init(start: String = "", _ steps: [ScriptStep]) {
        self.start = start
        self.steps = steps
    }

    /// The JSON file an error report carries.
    public func encoded() throws -> Data { contractOnly() }
    public init(decoding data: Data) throws { contractOnly() }
}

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
) async throws -> ScriptOutcome { contractOnly() }

/// A plain model for FugueCheck's own tests. Typing joins one undo step until the caret is moved, a
/// paste is a step of its own, and its one command is `deleteBackward`.
@MainActor
public final class SimpleTextModel: ScriptTarget {
    public init(_ text: String) { contractOnly() }
    public var text: String { contractOnly() }
    public var undoStepCount: Int { contractOnly() }
    public func insert(
        _ text: String, as input: ScriptInput, selections: [ScriptSelection]
    ) async throws -> [ScriptSelection] { contractOnly() }
    public func perform(
        _ command: String, arguments: [String: ScriptValue], selections: [ScriptSelection]
    ) async throws -> [ScriptSelection] { contractOnly() }
    public func undo(selections: [ScriptSelection]) async throws -> [ScriptSelection] { contractOnly() }
    public func redo(selections: [ScriptSelection]) async throws -> [ScriptSelection] { contractOnly() }
}

// MARK: Comparison with macOS's text box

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
) async throws -> [TextBoxDifference] { contractOnly() }

/// The word macOS's text box selects at a position, in characters.
@MainActor
public func textBoxWord(in text: String, at position: Int) -> Range<Int> { contractOnly() }

// MARK: Measurements

public enum MeasureUnit: String, Hashable, Sendable {
    case milliseconds = "ms"
    case bytes = "bytes"
}

public struct MeasuredResult: Hashable, Sendable {
    /// Spec and rule, such as "FugueText rule 11".
    public let rule: String
    public let what: String
    public let input: String
    public let unit: MeasureUnit
    /// Time: the counted runs in each round. Memory: 1.
    public let runs: Int
    /// Time: each round's 99th percentile, in the order the rounds ran. Memory: empty, as it is measured once.
    public let rounds: [Double]
    /// Time: the median of `rounds`, which alone decides whether the target is met. Memory: the bytes held.
    public let result: Double
    public let target: Double
    /// The last successful run's result, nil when there is none.
    public let previous: Double?
    /// GitHub's attempt number of this CI run: 1 for its first run, 2 and up for a rerun.
    public let attempt: Int

    /// A time measurement in milliseconds, judged by the median of its rounds.
    public init(
        rule: String, what: String, input: String, runs: Int, rounds: [Double],
        target: Double, previous: Double?, attempt: Int = 1
    ) { contractOnly() }

    /// A memory measurement in bytes, made once.
    public init(
        rule: String, what: String, input: String, bytes: Double, target: Double, previous: Double?, attempt: Int = 1
    ) { contractOnly() }

    /// `result` at or under the target.
    public var passed: Bool { contractOnly() }
    /// Passed, but at least 20% slower than `previous`; false without a previous result.
    public var isSlower: Bool { contractOnly() }
    /// Time: "<rule>: <what>, input <input>, 99th percentile <result> ms (median of rounds <round>, <round>,
    /// <round>, <round>), <runs> runs per round, target <target> ms, passed".
    /// Memory: "<rule>: <what>, input <input>, <result> bytes, target <target> bytes, passed".
    /// The last word is "failed" when the target is missed. Times have two decimals, bytes none. From a
    /// rerun (`attempt` above 1), ", attempt <attempt>" stands just before the last word.
    public var line: String { contractOnly() }
    /// "Warning: " and the slowdown when `isSlower`, otherwise nil.
    public var warning: String? { contractOnly() }
}

/// The smallest value that at least 99% of the values do not exceed.
public func percentile99(_ values: [Double]) -> Double { contractOnly() }

/// The middle value once sorted.
public func median(_ values: [Double]) -> Double { contractOnly() }

/// The variable `GITHUB_RUN_ATTEMPT` in `environment`; 1 when it is absent.
public func runAttempt(environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
    contractOnly()
}

/// Runs `body` in 4 rounds of `runs` counted runs each, with `warmUps` uncounted runs to warm up, and
/// takes each round's 99th percentile.
public func measureTime(
    rule: String, what: String, input: String, target: Double,
    runs: Int, warmUps: Int, previous: Double? = nil, attempt: Int = runAttempt(),
    _ body: () throws -> Void
) rethrows -> MeasuredResult { contractOnly() }

/// Runs `body` once and measures the memory its result holds on to.
public func measureMemory<Result>(
    rule: String, what: String, input: String, target: Double, previous: Double? = nil,
    attempt: Int = runAttempt(), _ body: () throws -> Result
) rethrows -> MeasuredResult { contractOnly() }

// MARK: Failure messages and known issues

/// "FugueText rule 3 failed" or "FugueText rules 3, 4 failed" from a test name such as
/// `fugueTextR3R4RoundTrip`; nil when the name carries no rule.
public func ruleLine(testName: String) -> String? { contractOnly() }

/// Runs a check that is known to fail now and then. A failure inside, whether a thrown error or a
/// failed `#expect`, does not turn CI red, and neither does a run where the check passes. The log gets
/// one line: "Known issue: <todo> <reason>".
public func knownIssue(_ todo: String, _ reason: String, _ body: () throws -> Void) { contractOnly() }
