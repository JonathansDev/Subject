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

    public static var standard: GeneratorLimits { fatalError("Unimplemented") }
}

public struct TextGenerator: Sendable {
    public init(limits: GeneratorLimits = .standard, includesRightToLeft: Bool = false) { fatalError("Unimplemented") }
    public func text(using generator: inout SeededGenerator) -> String { fatalError("Unimplemented") }
}
