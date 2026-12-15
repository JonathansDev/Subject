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
) -> PropertyFailure<Input>? { fatalError("Unimplemented") }

public func shrunkTexts(_ text: String) -> [String] { fatalError("Unimplemented") }
/// Leaves out steps, then shortens the text of the ones that stay.
public func shrunkEdits(_ edits: [AbstractEdit]) -> [[AbstractEdit]] { fatalError("Unimplemented") }
