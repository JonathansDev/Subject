import Foundation
import FugueCheck
import Testing

/// What the four tiers promise and FugueCheck's own tests can show; CI steps prove the rest.
@Suite struct TiersRules {
    // MARK: Rule 5

    private func seeds(
        _ tier: CheckTier, _ use: SeedUse = .property, base: String = "42", range: String? = nil, line: Int = 7
    ) -> [UInt64] {
        var environment = ["FUGUE_BASE_SEED": base]
        environment["FUGUE_SEED_RANGE"] = range
        return FugueCheck.seeds(
            for: tier, use: use, environment: environment, fileID: "SampleTests/Sample.swift", line: line)
    }

    @Test func fugueCheckTiersR5EveryTierHasItsNumberOfSeeds() {
        #expect(seeds(.push) == Array(1...64))
        #expect(seeds(.push, .reference) == Array(1...64))
        #expect(seeds(.merge) == Array(1...256))
        #expect(seeds(.merge, .reference) == Array(1...256))
        #expect(seeds(.step).count == 512)
        #expect(seeds(.step, .reference).count == 5_120)
        #expect(seeds(.phase).count == 51_200)
        #expect(seeds(.phase, .reference).count == 51_200)
    }

    /// The numbers were worked out apart from this code, from the published FNV-1a and SplitMix64 algorithms.
    @Test func fugueCheckTiersR5TheSeedsFollowFromTheBaseSeedAndThePlace() {
        let expected: [UInt64] = [
            16_187_323_792_895_353_574, 496_970_641_084_194_796, 7_925_991_742_113_193_401, 16_437_542_493_192_595_292,
        ]
        #expect(Array(seeds(.step).prefix(4)) == expected)
        #expect(seeds(.step, base: "43").first == 14_433_910_179_079_220_156)
        #expect(Array(seeds(.phase).prefix(512)) == seeds(.step))
        #expect(seeds(.step) == seeds(.step))
        #expect(Set(seeds(.step)).isDisjoint(with: seeds(.step, line: 8)), "two tests get seeds of their own")
    }

    @Test func fugueCheckTiersR5R8SeveralMacsShareTheSoak() {
        let whole = seeds(.phase)
        #expect(seeds(.phase, range: "0-25599") + seeds(.phase, range: "25600-51199") == whole)
        #expect(seeds(.phase, range: "7-7") == [whole[7]])
        #expect(seeds(.merge, range: "0-0").count == 256, "only the soak is shared")
    }

    // MARK: Rule 9

    /// Counts lines by adding and taking away the line breaks of what goes in and out, and so miscounts when a
    /// line feed lands behind a carriage return and the two become one break.
    private struct MiscountingText {
        var characters: [Character]
        var lineCount: Int

        init(_ text: String) {
            characters = Array(text)
            lineCount = Self.breaks(in: characters) + 1
        }

        static func breaks(in characters: some Sequence<Character>) -> Int {
            characters.reduce(0) { $1 == "\n" || $1 == "\r" || $1 == "\r\n" ? $0 + 1 : $0 }
        }

        mutating func replace(_ range: Range<Int>, with text: String) {
            lineCount += Self.breaks(in: text) - Self.breaks(in: characters[range])
            let joined = String(characters[..<range.lowerBound]) + text + String(characters[range.upperBound...])
            characters = Array(joined)
        }
    }

    /// True while the module and the model, which counts the whole text again, agree after every edit.
    private func agreesWithTheModel(_ edits: [AbstractEdit]) -> Bool {
        var module = MiscountingText(String(repeating: "\r", count: 40))
        for edit in edits {
            guard case .replace(let ranges, let text, _, _) = edit.clamped(toLength: module.characters.count),
                let range = ranges.first
            else { continue }
            module.replace(range, with: text)
            if module.lineCount != MiscountingText.breaks(in: module.characters) + 1 { return false }
        }
        return true
    }

    @Test func fugueCheckTiersR9ComparingWithAModelFindsAMiscountAndShrinksIt() throws {
        let failure = try #require(
            firstFailure(
                seeds: FugueCheck.seeds(for: .merge),
                generate: { EditGenerator().edits(count: 100, textLength: 40, using: &$0) },
                shrink: shrunkEdits,
                holds: agreesWithTheModel
            ))
        #expect(!agreesWithTheModel(failure.input))
        #expect(failure.input.count < 100)
        #expect(failure.message.contains(String(failure.seed)))
        #expect(failure.message.contains(String(reflecting: failure.input)))
    }
}
