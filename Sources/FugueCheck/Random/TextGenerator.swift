// Stub declarations matching Contracts/FugueCheck.swift; every executable body stops with fatalError.

public struct GeneratorLimits: Sendable, Equatable {
    public var textCharacters: Int
    public var largeCharacters: Int
    public var largeShare: Double
    public var shrinkSteps: Int

    public init(textCharacters: Int, largeCharacters: Int, largeShare: Double, shrinkSteps: Int) {
        self.textCharacters = textCharacters
        self.largeCharacters = largeCharacters
        self.largeShare = largeShare
        self.shrinkSteps = shrinkSteps
    }

    public static var standard: GeneratorLimits { fatalError("Unimplemented") }
}

public struct TextGenerator: Sendable {
    public init(limits: GeneratorLimits = .standard, includesRightToLeft: Bool = false) { fatalError("Unimplemented") }
    public func text(using generator: inout SeededGenerator) -> String { fatalError("Unimplemented") }
}
