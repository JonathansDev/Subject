import Foundation
import FugueCheck
import Testing

@Suite struct RandomRules {
    // MARK: Rule 1

    /// The numbers come from SplitMix64's published algorithm, worked out apart from this code.
    @Test func fugueCheckR1GeneratorIsSplitMix64() {
        var generator = SeededGenerator(seed: 1_234_567)
        let numbers = (0..<5).map { _ in generator.next() }
        #expect(
            numbers == [
                6_457_827_717_110_365_317, 3_203_168_211_198_807_973, 9_817_491_932_198_370_423,
                4_593_380_528_125_082_431, 16_408_922_859_458_223_821,
            ])
    }

    @Test(arguments: [1, 2, 99] as [UInt64])
    func fugueCheckR1SameSeedGivesSameInput(seed: UInt64) {
        func draw() -> ([String], [AbstractEdit]) {
            var generator = SeededGenerator(seed: seed)
            let texts = (0..<20).map { _ in TextGenerator().text(using: &generator) }
            return (texts, EditGenerator().edits(count: 50, textLength: 30, using: &generator))
        }
        let (first, second) = (draw(), draw())
        #expect(first.0 == second.0)
        #expect(first.1 == second.1)
    }

    @Test func fugueCheckR1OnlyTheCompleteTierDrawsNewSeeds() {
        #expect(seeds(for: .quick) == seeds(for: .quick))
        #expect(seeds(for: .merge) == seeds(for: .merge))
        #expect(Set(seeds(for: .merge)).isStrictSuperset(of: seeds(for: .quick)))
        #expect(!seeds(for: .quick).isEmpty)
        #expect(seeds(for: .complete) != seeds(for: .complete))
    }

    @Test func fugueCheckR1PropertyTestsTakeTheSeedsOfTheTierCIRuns() {
        #expect(CheckTier(environment: [:]) == .quick)
        #expect(CheckTier(environment: ["FUGUE_TIER": "quick"]) == .quick)
        #expect(CheckTier(environment: ["FUGUE_TIER": "merge"]) == .merge)
        #expect(CheckTier(environment: ["FUGUE_TIER": "complete"]) == .complete)
        #expect(CheckTier.current == CheckTier(environment: ProcessInfo.processInfo.environment))
    }

    // MARK: Rule 2

    private func isEmoji(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.isEmojiPresentation }
    }

    @Test func fugueCheckR2FailureShrinksToTheSmallestInput() throws {
        let failure = try #require(
            firstFailure(
                seeds: Array(1...200),
                generate: { generator in TextGenerator().text(using: &generator) + "a😀b" },
                shrink: shrunkTexts,
                holds: { text in !text.contains(where: isEmoji) }
            ))
        #expect(failure.input.count == 1)
        #expect(failure.input.allSatisfy(isEmoji))
        #expect(!failure.reachedShrinkLimit)
        #expect(failure.message.contains(String(failure.seed)))
        #expect(failure.message.contains(String(reflecting: failure.input)))
        #expect(!failure.message.contains("not fully shrunk"))
    }

    @Test func fugueCheckR2ShrinkingStopsAtItsLimitAndSaysSo() throws {
        let failure = try #require(
            firstFailure(
                seeds: [1],
                shrinkSteps: 3,
                generate: { _ in 1_000 },
                shrink: { number in number > 0 ? [number - 1] : [] },
                holds: { _ in false }
            ))
        #expect(failure.reachedShrinkLimit)
        #expect(failure.input == 997)
        #expect(failure.message.contains("not fully shrunk"))
    }

    @Test func fugueCheckR2APropertyThatHoldsReportsNothing() {
        let failure = firstFailure(
            seeds: Array(1...20), generate: { $0.next() }, shrink: { _ in [] }, holds: { _ in true }
        )
        #expect(failure == nil)
    }

    @Test func fugueCheckR2AThrowingPropertyCountsAsFailed() {
        struct Broken: Error {}
        let failure = firstFailure(
            seeds: [1], generate: { _ in 0 }, shrink: { _ in [] }, holds: { _ in throw Broken() }
        )
        #expect(failure?.input == 0)
    }

    @Test func fugueCheckR2PositionsBeyondTheTextMoveToItsEnd() {
        let edit = AbstractEdit.replace([1..<2, 4..<9, 12..<20], with: "x", author: .user, undoneBy: .user)
        guard case .replace(let ranges, let text, _, _) = edit.clamped(toLength: 5) else {
            Issue.record("clamping changed the kind of edit")
            return
        }
        #expect(ranges.first == 1..<2)
        #expect(ranges.dropFirst().first == 4..<5)
        #expect(ranges.allSatisfy { $0.upperBound <= 5 })
        #expect(text == "x")
        #expect(AbstractEdit.undo(.user).clamped(toLength: 0) == .undo(.user))
    }

    // MARK: Rule 3

    private struct Feature: Sendable {
        let name: String
        let isIn: @Sendable (String) -> Bool

        init(_ name: String, _ isIn: @escaping @Sendable (String) -> Bool) {
            self.name = name
            self.isIn = isIn
        }

        /// Any scalar in Unicode's own range, so the check does not lean on the generator's tables.
        static func scalar(_ name: String, _ range: ClosedRange<UInt32>) -> Feature {
            Feature(name) { text in text.unicodeScalars.contains { range.contains($0.value) } }
        }

        static func character(_ name: String, _ character: Character) -> Feature {
            Feature(name) { text in text.contains(character) }
        }
    }

    private static let features: [Feature] = [
        .scalar("English", 0x61...0x7A),
        .scalar("Chinese", 0x4E00...0x9FFF),
        .scalar("supplementary Han", 0x20000...0x3FFFF),
        .scalar("ideographic variation selector", 0xE0100...0xE01EF),
        .scalar("U+FE0F", 0xFE0F...0xFE0F),
        .scalar("kana", 0x3041...0x30FF),
        .scalar("Hangul syllable", 0xAC00...0xD7A3),
        .scalar("decomposed Hangul", 0x1100...0x11FF),
        .scalar("combining mark", 0x0300...0x036F),
        .scalar("skin tone", 0x1F3FB...0x1F3FF),
        .scalar("several people", 0x200D...0x200D),
        Feature("flag") { text in
            text.contains { character in
                let scalars = character.unicodeScalars
                return scalars.count == 2 && scalars.allSatisfy { (0x1F1E6...0x1F1FF).contains($0.value) }
            }
        },
        .character("LF", "\n"),
        .character("CRLF", "\r\n"),
        .character("CR", "\r"),
        .character("space", " "),
        .character("tab", "\t"),
        Feature("empty") { text in text.isEmpty },
    ]

    @Test func fugueCheckR3EveryKindOfTextAppearsWithinTheLimits() {
        let limits = GeneratorLimits.standard
        var generator = SeededGenerator(seed: 1)
        var missing = Set(Self.features.map(\.name))
        var large = 0
        var longLine = false
        var manyLines = false
        for _ in 0..<10_000 {
            let text = TextGenerator().text(using: &generator)
            let count = text.count
            #expect(count <= limits.largeCharacters)
            if count > limits.textCharacters {
                large += 1
                let lines = text.split(omittingEmptySubsequences: false) { ["\n", "\r\n", "\r"].contains($0) }
                if lines.count > 10_000 { manyLines = true }
                if lines.contains(where: { $0.count > limits.textCharacters }) { longLine = true }
            } else {
                for feature in Self.features where missing.contains(feature.name) && feature.isIn(text) {
                    missing.remove(feature.name)
                }
            }
        }
        #expect(missing.isEmpty, "never generated: \(missing.sorted())")
        #expect(manyLines)
        #expect(longLine)
        #expect(large <= 200, "large texts are more than 2% of the total")
    }

    @Test func fugueCheckR3RightToLeftTextOnlyOnRequest() {
        func hasArabicOrHebrew(_ text: String) -> Bool {
            text.unicodeScalars.contains { (0x0590...0x06FF).contains($0.value) }
        }
        func texts(includesRightToLeft: Bool) -> [String] {
            var generator = SeededGenerator(seed: 3)
            let source = TextGenerator(includesRightToLeft: includesRightToLeft)
            return (0..<1_000).map { _ in source.text(using: &generator) }
        }
        #expect(!texts(includesRightToLeft: false).contains(where: hasArabicOrHebrew))
        #expect(texts(includesRightToLeft: true).contains(where: hasArabicOrHebrew))
    }

    // MARK: Rule 4

    @Test func fugueCheckR4EveryKindOfEditAppears() {
        var generator = SeededGenerator(seed: 1)
        let edits = EditGenerator().edits(count: 10_000, textLength: 500, using: &generator)
        #expect(edits.count == 10_000)

        var kinds: Set<String> = []
        for edit in edits {
            switch edit {
            case .undo: kinds.insert("undo")
            case .redo: kinds.insert("redo")
            case .replace(let ranges, let text, let author, let undoneBy):
                #expect(!ranges.isEmpty)
                #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
                if ranges.count > 1 { kinds.insert("several selections") }
                if ranges.allSatisfy(\.isEmpty) && !text.isEmpty { kinds.insert("insert") }
                if ranges.contains(where: { !$0.isEmpty }) { kinds.insert(text.isEmpty ? "delete" : "replace") }
                if case .agent = author { kinds.insert("agent") }
                if case .tool = author, undoneBy == .user { kinds.insert("tool the user ran") }
            }
        }
        #expect(
            kinds == [
                "undo", "redo", "several selections", "insert", "delete", "replace", "agent", "tool the user ran",
            ])
    }

    @Test func fugueCheckR4ShrinkingCanLeaveOutAnyStep() {
        let edits: [AbstractEdit] = [
            .replace([0..<0], with: "one", author: .user, undoneBy: .user),
            .undo(.user),
            .replace([0..<0], with: "two", author: .agent("Claude"), undoneBy: .agent("Claude")),
        ]
        let smaller = Set(shrunkEdits(edits))
        for index in edits.indices {
            var without = edits
            without.remove(at: index)
            #expect(smaller.contains(without), "step \(index) cannot be left out")
        }
    }
}
