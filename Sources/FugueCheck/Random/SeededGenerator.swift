/// SplitMix64, so one seed gives the same numbers on every machine.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    public init(seed: UInt64) { fatalError("Unimplemented") }
    public mutating func next() -> UInt64 { fatalError("Unimplemented") }
}

public enum CheckTier: String, Sendable, CaseIterable {
    case quick, merge, complete
}

/// The seeds a tier runs with. `quick` and `merge` are fixed lists and `merge` contains `quick`;
/// every call for `complete` draws new ones.
public func seeds(for tier: CheckTier) -> [UInt64] { fatalError("Unimplemented") }
