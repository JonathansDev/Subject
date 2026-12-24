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
    case push, merge, step, phase

    /// The tier the variable `FUGUE_TIER` names in `environment`; push when the variable is absent.
    /// Any other value stops the program with a message naming the four tiers.
    public init(environment: [String: String]) {
        do {
            self = try Self.parse(environment: environment)
        } catch {
            fatalError(error.description)
        }
    }

    /// The tier this process runs in: `CheckTier(environment: ProcessInfo.processInfo.environment)`.
    /// Property tests take their seeds from it, as `@Test(arguments: seeds(for: .current))`.
    public static var current: CheckTier {
        CheckTier(environment: ProcessInfo.processInfo.environment)
    }

    internal static func parse(environment: [String: String]) throws(SeedEnvironmentError) -> CheckTier {
        guard let raw = environment["FUGUE_TIER"] else {
            return .push
        }
        guard let tier = CheckTier(rawValue: raw) else {
            throw SeedEnvironmentError("Invalid FUGUE_TIER '\(raw)': expected push, merge, step or phase.")
        }
        return tier
    }
}

public enum SeedUse: Sendable, CaseIterable {
    case property
    /// A test that compares a module with a simple reference model at every step.
    case reference
}

internal struct SeedEnvironmentError: Error, Equatable, Sendable, CustomStringConvertible {
    internal let description: String

    internal init(_ description: String) {
        self.description = description
    }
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
) -> [UInt64] {
    do {
        return try parseSeeds(for: tier, use: use, environment: environment, fileID: fileID, line: line)
    } catch {
        fatalError(error.description)
    }
}

internal func parseSeeds(
    for tier: CheckTier, use: SeedUse = .property,
    environment: [String: String],
    fileID: String, line: Int
) throws(SeedEnvironmentError) -> [UInt64] {
    switch tier {
    case .push:
        return Array(UInt64(1)...64)
    case .merge:
        return Array(UInt64(1)...256)
    case .step:
        let base = try parseBaseSeed(environment: environment)
        let count = use == .reference ? 5_120 : 512
        return derivedSeeds(base: base, fileID: fileID, line: line, range: 0...(count - 1))
    case .phase:
        let base = try parseBaseSeed(environment: environment)
        let count = 51_200
        let range = try parseSeedRange(environment: environment, count: count)
        return derivedSeeds(base: base, fileID: fileID, line: line, range: range)
    }
}

internal func parseBaseSeed(environment: [String: String]) throws(SeedEnvironmentError) -> UInt64 {
    guard let raw = environment["FUGUE_BASE_SEED"] else {
        return 0
    }
    guard !raw.isEmpty,
        raw.allSatisfy({ $0.isASCII && $0.isNumber }),
        let value = UInt64(raw)
    else {
        throw SeedEnvironmentError("Invalid FUGUE_BASE_SEED '\(raw)': expected a non-negative 64-bit integer.")
    }
    return value
}

internal func parseSeedRange(
    environment: [String: String], count: Int
) throws(SeedEnvironmentError) -> ClosedRange<Int> {
    guard count > 0 else {
        throw SeedEnvironmentError("Invalid seed count \(count).")
    }
    guard let raw = environment["FUGUE_SEED_RANGE"] else {
        return 0...(count - 1)
    }
    let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 2,
        let firstPart = parts.first, let lastPart = parts.last,
        !firstPart.isEmpty, !lastPart.isEmpty,
        firstPart.allSatisfy({ $0.isASCII && $0.isNumber }),
        lastPart.allSatisfy({ $0.isASCII && $0.isNumber }),
        let first = Int(firstPart), let last = Int(lastPart),
        first >= 0, first <= last, last < count
    else {
        throw SeedEnvironmentError(
            "Invalid FUGUE_SEED_RANGE '\(raw)': expected <first>-<last> within 0...\(count - 1)."
        )
    }
    return first...last
}

private func derivedSeeds(base: UInt64, fileID: String, line: Int, range: ClosedRange<Int>) -> [UInt64] {
    let place = fnv1a64("\(fileID):\(line)")
    var generator = SeededGenerator(seed: base ^ place)
    for _ in 0..<range.lowerBound {
        _ = generator.next()
    }
    var result: [UInt64] = []
    result.reserveCapacity(range.count)
    for _ in range {
        result.append(generator.next())
    }
    return result
}

private func fnv1a64(_ text: String) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    let prime: UInt64 = 0x0000_0100_0000_01B3
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash &*= prime
    }
    return hash
}
