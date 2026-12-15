// Stub declarations matching Contracts/FugueCheck.swift; every executable body stops with fatalError.

public struct PropertyFailure<Input: Sendable>: Error, Sendable {
    public let seed: UInt64
    public let input: Input
    public let reachedShrinkLimit: Bool
    public let message: String

    public init(seed: UInt64, input: Input, reachedShrinkLimit: Bool, message: String) {
        self.seed = seed
        self.input = input
        self.reachedShrinkLimit = reachedShrinkLimit
        self.message = message
    }
}

public func firstFailure<Input: Sendable>(
    seeds: [UInt64],
    shrinkSteps: Int = GeneratorLimits.standard.shrinkSteps,
    generate: (inout SeededGenerator) -> Input,
    shrink: (Input) -> [Input],
    holds: (Input) throws -> Bool
) -> PropertyFailure<Input>? { fatalError("Unimplemented") }

public func shrunkTexts(_ text: String) -> [String] { fatalError("Unimplemented") }

public func shrunkEdits(_ edits: [AbstractEdit]) -> [[AbstractEdit]] { fatalError("Unimplemented") }
