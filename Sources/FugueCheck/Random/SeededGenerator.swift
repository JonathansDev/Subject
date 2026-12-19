import Foundation

/// SplitMix64, so one seed gives the same numbers on every machine.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        self.state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

public enum CheckTier: String, Sendable, CaseIterable {
    case quick, merge, complete

    /// The tier the variable `FUGUE_TIER` names in `environment` (`quick`, `merge` or `complete`);
    /// quick when the variable is absent.
    public init(environment: [String: String]) {
        if let raw = environment["FUGUE_TIER"], let tier = CheckTier(rawValue: raw) {
            self = tier
        } else {
            self = .quick
        }
    }

    /// The tier this process runs in: `CheckTier(environment: ProcessInfo.processInfo.environment)`.
    /// Property tests take their seeds from it, as `@Test(arguments: seeds(for: .current))`.
    public static var current: CheckTier {
        CheckTier(environment: ProcessInfo.processInfo.environment)
    }
}

/// The seeds a tier runs with. `quick` and `merge` are fixed lists and `merge` contains `quick`;
/// every call for `complete` draws new ones.
public func seeds(for tier: CheckTier) -> [UInt64] {
    switch tier {
    case .quick:
        return Array(UInt64(1)...64)
    case .merge:
        return Array(UInt64(1)...256)
    case .complete:
        var system = SystemRandomNumberGenerator()
        return (0..<512).map { _ in system.next() }
    }
}
