// Stub declarations matching Contracts/FugueCheck.swift; every executable body stops with fatalError.

public struct SeededGenerator: RandomNumberGenerator, Sendable {
    public init(seed: UInt64) { fatalError("Unimplemented") }
    public mutating func next() -> UInt64 { fatalError("Unimplemented") }
}

public enum CheckTier: String, Sendable, CaseIterable {
    case quick, merge, complete
}

public func seeds(for tier: CheckTier) -> [UInt64] { fatalError("Unimplemented") }
