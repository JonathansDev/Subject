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

    public static var standard: GeneratorLimits {
        GeneratorLimits(
            textCharacters: 200,
            largeCharacters: 25_000,
            largeShare: 0.01,
            shrinkSteps: 500
        )
    }
}

/// Generates deterministic plain text covering tricky Unicode characters, line breaks, and size extremes.
public struct TextGenerator: Sendable {
    private let limits: GeneratorLimits
    private let includesRightToLeft: Bool

    public init(limits: GeneratorLimits = .standard, includesRightToLeft: Bool = false) {
        self.limits = limits
        self.includesRightToLeft = includesRightToLeft
    }

    public func text(using generator: inout SeededGenerator) -> String {
        let ordinaryLimit = max(0, limits.textCharacters)
        let largeLimit = max(ordinaryLimit, limits.largeCharacters)
        let clampedShare = min(max(limits.largeShare, 0.0), 1.0)

        if largeLimit > ordinaryLimit && clampedShare > 0.0 {
            let draw = Self.uniformUnit(using: &generator)
            if draw < clampedShare {
                return largeText(ordinaryLimit: ordinaryLimit, largeLimit: largeLimit, using: &generator)
            }
        }

        return ordinaryText(limit: ordinaryLimit, using: &generator)
    }

    /// Generates a short non-empty snippet for edit replacements.
    func snippet(maxCharacters: Int, using generator: inout SeededGenerator) -> String {
        let limit = max(1, maxCharacters)
        let count = Int.random(in: 1...limit, using: &generator)
        return buildText(count: count, includeLineBreaks: true, using: &generator)
    }

    private func ordinaryText(limit: Int, using generator: inout SeededGenerator) -> String {
        guard limit > 0 else { return "" }
        if Int.random(in: 0..<20, using: &generator) == 0 {
            return ""
        }
        let upper = Int.random(in: 0..<2, using: &generator) == 0 ? min(32, limit) : limit
        let count = Int.random(in: 1...upper, using: &generator)
        return buildText(count: count, includeLineBreaks: true, using: &generator)
    }

    private func largeText(ordinaryLimit: Int, largeLimit: Int, using generator: inout SeededGenerator) -> String {
        let generateManyLines = (generator.next() & 1) == 0
        if generateManyLines {
            return manyLinesText(ordinaryLimit: ordinaryLimit, largeLimit: largeLimit, using: &generator)
        } else {
            return longLineText(ordinaryLimit: ordinaryLimit, largeLimit: largeLimit, using: &generator)
        }
    }

    private func longLineText(ordinaryLimit: Int, largeLimit: Int, using generator: inout SeededGenerator) -> String {
        let minLength = ordinaryLimit + 1
        let maxLength = min(largeLimit, max(minLength, ordinaryLimit * 10))
        let count = Int.random(in: minLength...maxLength, using: &generator)
        return buildText(count: count, includeLineBreaks: false, using: &generator)
    }

    private func manyLinesText(ordinaryLimit: Int, largeLimit: Int, using generator: inout SeededGenerator) -> String {
        let lineBreak = Self.pick(from: Self.lineBreaks, using: &generator)
        let lineBreakCount: Int
        let extraCount: Int

        if largeLimit >= 10_001 {
            let maxBreaks = min(largeLimit, 11_000)
            lineBreakCount = Int.random(in: 10_001...maxBreaks, using: &generator)
            let minExtra = max(0, ordinaryLimit + 1 - lineBreakCount)
            let maxExtra = min(largeLimit - lineBreakCount, max(minExtra, 4_000))
            extraCount = minExtra <= maxExtra ? Int.random(in: minExtra...maxExtra, using: &generator) : minExtra
        } else {
            let total = Int.random(in: (ordinaryLimit + 1)...largeLimit, using: &generator)
            lineBreakCount = max(1, (total * 7) / 10)
            extraCount = total - lineBreakCount
        }

        let total = lineBreakCount + extraCount
        var result = ""
        result.reserveCapacity(total * 2)

        var remainingBreaks = lineBreakCount
        var remainingExtras = extraCount
        while remainingBreaks > 0 || remainingExtras > 0 {
            let remaining = remainingBreaks + remainingExtras
            let pickBreak = Int.random(in: 0..<remaining, using: &generator) < remainingBreaks
            if pickBreak {
                result.append(lineBreak)
                remainingBreaks -= 1
            } else {
                result.append(pickAtom(includeLineBreaks: false, using: &generator))
                remainingExtras -= 1
            }
        }
        return result
    }

    private func buildText(count: Int, includeLineBreaks: Bool, using generator: inout SeededGenerator) -> String {
        var result = ""
        result.reserveCapacity(count * 3)
        var previousWasCR = false
        for _ in 0..<count {
            var atom = pickAtom(includeLineBreaks: includeLineBreaks, using: &generator)
            if previousWasCR && atom == "\n" {
                atom = " "
            }
            result.append(atom)
            previousWasCR = (atom == "\r")
        }
        return result
    }

    private func pickAtom(includeLineBreaks: Bool, using generator: inout SeededGenerator) -> String {
        let pools: [[String]]
        if includeLineBreaks {
            pools = includesRightToLeft ? Self.allPoolsWithRTL : Self.allPools
        } else {
            pools = includesRightToLeft ? Self.inlinePoolsWithRTL : Self.inlinePools
        }
        let pool = Self.pick(from: pools, using: &generator)
        return Self.pick(from: pool, using: &generator)
    }

    private static func pick<Element>(from array: [Element], using generator: inout SeededGenerator) -> Element {
        let index = Int.random(in: 0..<array.count, using: &generator)
        return array[index]
    }

    private static func uniformUnit(using generator: inout SeededGenerator) -> Double {
        Double(generator.next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    // Each element in every pool is a complete extended grapheme cluster that does not merge with
    // neighboring elements (except standalone "\r" before "\n", handled in `buildText`).
    private static let english: [String] = [
        "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
        "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
        "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M",
        "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z",
        "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
        ".", ",", ";", ":", "(", ")", "{", "}", "[", "]", "/", "_", "-", "+", "=",
    ]

    private static let chinese: [String] = [
        "繁", "體", "中", "文", "臺", "灣", "編", "輯", "器", "測",
        "試", "简", "体", "编", "辑", "测", "试", "字", "行", "檔",
    ]

    private static let supplementaryHan: [String] = [
        "\u{20BB7}", "\u{20000}", "\u{2000B}", "\u{2A6A5}", "\u{2B81C}", "\u{2CEB0}",
    ]

    private static let ideographicVariation: [String] = [
        "\u{908A}\u{E0100}", "\u{845B}\u{E0100}", "\u{8FBB}\u{E0101}",
        "\u{9AA8}\u{E0100}", "\u{76F4}\u{E0101}",
    ]

    private static let variationSelectorFE0F: [String] = [
        "\u{2764}\u{FE0F}", "\u{2600}\u{FE0F}", "\u{2328}\u{FE0F}",
        "\u{2708}\u{FE0F}", "\u{26A0}\u{FE0F}",
    ]

    private static let kana: [String] = [
        "あ", "い", "う", "え", "お", "か", "き", "く", "け", "こ",
        "ア", "イ", "ウ", "エ", "オ", "カ", "キ", "ク", "ケ", "コ",
    ]

    private static let hangulSyllable: [String] = [
        "한", "글", "가", "나", "다", "라", "마", "바", "사", "아",
    ]

    private static let decomposedHangul: [String] = [
        "\u{1112}\u{1161}\u{11AB}",
        "\u{1100}\u{1161}\u{11A8}",
        "\u{1102}\u{1165}\u{11AF}",
        "\u{1103}\u{116E}\u{11B7}",
    ]

    private static let combiningMark: [String] = [
        "e\u{0301}", "a\u{0300}", "o\u{0302}", "u\u{0308}", "n\u{0303}", "c\u{0327}\u{0301}",
    ]

    private static let skinToneEmoji: [String] = [
        "\u{1F44D}\u{1F3FB}", "\u{1F44B}\u{1F3FC}", "\u{1F44D}\u{1F3FD}",
        "\u{1F64F}\u{1F3FE}", "\u{1F9D1}\u{1F3FF}",
    ]

    private static let zwjEmoji: [String] = [
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}",
        "\u{1F469}\u{200D}\u{1F4BB}",
        "\u{1F9D1}\u{200D}\u{1F91D}\u{200D}\u{1F9D1}",
        "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F466}",
    ]

    private static let flags: [String] = [
        "\u{1F1F9}\u{1F1FC}", "\u{1F1EF}\u{1F1F5}", "\u{1F1FA}\u{1F1F8}",
        "\u{1F1F0}\u{1F1F7}", "\u{1F1EC}\u{1F1E7}",
    ]

    private static let lineBreaks: [String] = ["\n", "\r\n", "\r"]

    private static let whitespace: [String] = [" ", "\t"]

    private static let rightToLeft: [String] = [
        "\u{0645}", "\u{0631}", "\u{062D}", "\u{0628}", "\u{0627}",
        "\u{05E9}", "\u{05DC}", "\u{05D5}", "\u{05DD}",
    ]

    private static let inlinePools: [[String]] = [
        english, english, chinese, chinese, supplementaryHan, ideographicVariation,
        variationSelectorFE0F, kana, hangulSyllable, decomposedHangul,
        combiningMark, skinToneEmoji, zwjEmoji, flags, whitespace,
    ]

    private static let inlinePoolsWithRTL: [[String]] = inlinePools + [rightToLeft]

    private static let allPools: [[String]] = inlinePools + [lineBreaks]

    private static let allPoolsWithRTL: [[String]] = inlinePoolsWithRTL + [lineBreaks]
}
