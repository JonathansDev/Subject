/// A snapshot of the registry that can be searched off the main actor. Retired names are not in it.
public struct CommandIndex: Sendable {
    struct Entry: Sendable {
        let name: String
        let englishTitle: String
        let englishLowercased: String
        let displayTitle: String
        let unavailableReason: String?
        let recentRank: Int?
        fileprivate let englishForm: SearchForm
        fileprivate let localizedForm: SearchForm?

        init(
            name: String,
            englishTitle: String,
            displayTitle: String,
            unavailableReason: String?,
            recentRank: Int?
        ) {
            let englishLower = englishTitle.lowercased()
            self.name = name
            self.englishTitle = englishTitle
            self.englishLowercased = englishLower
            self.displayTitle = displayTitle
            self.unavailableReason = unavailableReason
            self.recentRank = recentRank
            self.englishForm = SearchForm(lowercased: englishLower)
            self.localizedForm = displayTitle == englishTitle ? nil : SearchForm(lowercased: displayTitle.lowercased())
        }
    }

    private let entries: [Entry]

    init(entries: [Entry]) {
        self.entries = entries.sorted { lhs, rhs in
            let lhsUnavailable = lhs.unavailableReason != nil
            let rhsUnavailable = rhs.unavailableReason != nil
            if lhsUnavailable != rhsUnavailable {
                return !lhsUnavailable
            }
            switch (lhs.recentRank, rhs.recentRank) {
            case (let left?, let right?) where left != right:
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }
            if lhs.englishLowercased != rhs.englishLowercased {
                return lhs.englishLowercased < rhs.englishLowercased
            }
            if lhs.englishTitle != rhs.englishTitle {
                return lhs.englishTitle < rhs.englishTitle
            }
            return lhs.name < rhs.name
        }
    }

    public func search(_ query: String) -> [CommandMatch] {
        if query.isEmpty {
            return entries.map {
                CommandMatch(
                    name: $0.name,
                    title: $0.displayTitle,
                    level: nil,
                    unavailableReason: $0.unavailableReason
                )
            }
        }

        let prepared = PreparedQuery(query)
        var buckets: [[CommandMatch]] = Array(repeating: [], count: 12)
        var total = 0

        for entry in entries {
            let englishRank = entry.englishForm.match(prepared)
            let localizedRank = entry.localizedForm?.match(prepared)
            let best: MatchRank?
            switch (englishRank, localizedRank) {
            case (let left?, let right?):
                best = left < right ? left : right
            case (let left?, nil):
                best = left
            case (nil, let right?):
                best = right
            case (nil, nil):
                best = nil
            }
            guard let rank = best else { continue }
            let bucketIndex = (entry.unavailableReason == nil ? 0 : 6) + rank.bucketIndex
            buckets[bucketIndex].append(
                CommandMatch(
                    name: entry.name,
                    title: entry.displayTitle,
                    level: rank.level,
                    unavailableReason: entry.unavailableReason
                )
            )
            total += 1
        }

        var results: [CommandMatch] = []
        results.reserveCapacity(total)
        for bucket in buckets {
            results.append(contentsOf: bucket)
        }
        return results
    }
}

private struct ASCIIMask: Sendable {
    let low: UInt64
    let high: UInt64

    init(bytes: [UInt8]) {
        var low: UInt64 = 0
        var high: UInt64 = 0
        for byte in bytes {
            if byte < 64 {
                low |= 1 &<< UInt64(byte)
            } else if byte < 128 {
                high |= 1 &<< UInt64(byte - 64)
            }
        }
        self.low = low
        self.high = high
    }

    func containsAll(of other: ASCIIMask) -> Bool {
        (low & other.low) == other.low && (high & other.high) == other.high
    }
}

private struct ScalarSummary: Sendable {
    let lowMask: UInt64
    let highMask: UInt64
    let minScalar: UInt32
    let maxScalar: UInt32

    init(scalars: [UInt32]) {
        var low: UInt64 = 0
        var high: UInt64 = 0
        var minimum = UInt32.max
        var maximum: UInt32 = 0
        for scalar in scalars {
            low |= 1 &<< UInt64(scalar & 63)
            high |= 1 &<< UInt64((scalar &>> 6) & 63)
            if scalar < minimum { minimum = scalar }
            if scalar > maximum { maximum = scalar }
        }
        self.lowMask = low
        self.highMask = high
        self.minScalar = minimum
        self.maxScalar = maximum
    }

    func mayContainAll(of other: ScalarSummary) -> Bool {
        other.minScalar >= minScalar
            && other.maxScalar <= maxScalar
            && (lowMask & other.lowMask) == other.lowMask
            && (highMask & other.highMask) == other.highMask
    }
}

private struct MatchRank: Comparable, Sendable {
    let level: MatchLevel
    let isFullAcronym: Bool

    var bucketIndex: Int {
        switch level {
        case .exact: 0
        case .prefix: 1
        case .acronym: isFullAcronym ? 2 : 3
        case .substring: 4
        case .subsequence: 5
        }
    }

    static func < (lhs: MatchRank, rhs: MatchRank) -> Bool {
        lhs.bucketIndex < rhs.bucketIndex
    }
}

/// True for scalars that always form a standalone grapheme with no canonical decompositions
/// (ASCII excluding CR, plus CJK Unified Ideographs and Extension A).
private func isSimpleScalar(_ value: UInt32) -> Bool {
    (value < 0x80 && value != 0x0D)
        || (value >= 0x4E00 && value <= 0x9FFF)
        || (value >= 0x3400 && value <= 0x4DBF)
}

private func extractSimpleScalars(from lowercased: String) -> [UInt32]? {
    var scalars: [UInt32] = []
    scalars.reserveCapacity(lowercased.unicodeScalars.count)
    for scalar in lowercased.unicodeScalars {
        let value = scalar.value
        guard isSimpleScalar(value) else { return nil }
        scalars.append(value)
    }
    return scalars
}

private struct PreparedQuery {
    let asciiBytes: [UInt8]?
    let asciiMask: ASCIIMask?
    let simpleScalars: [UInt32]?
    let scalarSummary: ScalarSummary?
    let characters: [Character]

    init(_ raw: String) {
        let lowercased = raw.lowercased()
        let bytes = Array(lowercased.utf8)
        if bytes.allSatisfy({ $0 < 128 && $0 != 13 }) {
            let scalars = bytes.map(UInt32.init)
            self.asciiBytes = bytes
            self.asciiMask = ASCIIMask(bytes: bytes)
            self.simpleScalars = scalars
            self.scalarSummary = ScalarSummary(scalars: scalars)
            self.characters = bytes.map { Character(Unicode.Scalar($0)) }
        } else if let scalars = extractSimpleScalars(from: lowercased) {
            self.asciiBytes = nil
            self.asciiMask = nil
            self.simpleScalars = scalars
            self.scalarSummary = ScalarSummary(scalars: scalars)
            self.characters = scalars.compactMap(Unicode.Scalar.init).map(Character.init)
        } else {
            self.asciiBytes = nil
            self.asciiMask = nil
            self.simpleScalars = nil
            self.scalarSummary = nil
            self.characters = Array(lowercased)
        }
    }
}

private enum SearchForm: Sendable {
    case ascii(ASCIIForm)
    case scalar(ScalarForm)
    case unicode(UnicodeForm)

    init(lowercased: String) {
        if let ascii = ASCIIForm(lowercased: lowercased) {
            self = .ascii(ascii)
        } else if let scalar = ScalarForm(lowercased: lowercased) {
            self = .scalar(scalar)
        } else {
            self = .unicode(UnicodeForm(lowercased: lowercased))
        }
    }

    func match(_ query: PreparedQuery) -> MatchRank? {
        switch self {
        case .ascii(let form):
            guard let queryBytes = query.asciiBytes, let queryMask = query.asciiMask else { return nil }
            return form.match(queryBytes, mask: queryMask)
        case .scalar(let form):
            if let queryScalars = query.simpleScalars, let querySummary = query.scalarSummary {
                return form.match(queryScalars, summary: querySummary)
            }
            return form.matchCharacters(query.characters)
        case .unicode(let form):
            return form.match(query.characters)
        }
    }
}

private struct ASCIIForm: Sendable {
    private let bytes: [UInt8]
    private let initials: [UInt8]
    private let mask: ASCIIMask

    init?(lowercased: String) {
        let bytes = Array(lowercased.utf8)
        guard bytes.allSatisfy({ $0 < 128 && $0 != 13 }) else { return nil }
        var initials: [UInt8] = []
        var previousWasSpace = true
        for byte in bytes {
            if byte == 0x20 {
                previousWasSpace = true
            } else if previousWasSpace {
                initials.append(byte)
                previousWasSpace = false
            }
        }
        self.bytes = bytes
        self.initials = initials
        self.mask = ASCIIMask(bytes: bytes)
    }

    func match(_ query: [UInt8], mask queryMask: ASCIIMask) -> MatchRank? {
        guard mask.containsAll(of: queryMask) else { return nil }
        return matchSequence(bytes, initials: initials, against: query)
    }
}

private struct ScalarForm: Sendable {
    private let scalars: [UInt32]
    private let initials: [UInt32]
    private let summary: ScalarSummary

    init?(lowercased: String) {
        guard let scalars = extractSimpleScalars(from: lowercased) else { return nil }
        var initials: [UInt32] = []
        var previousWasSpace = true
        for scalar in scalars {
            if scalar == 0x20 {
                previousWasSpace = true
            } else if previousWasSpace {
                initials.append(scalar)
                previousWasSpace = false
            }
        }
        self.scalars = scalars
        self.initials = initials
        self.summary = ScalarSummary(scalars: scalars)
    }

    func match(_ query: [UInt32], summary querySummary: ScalarSummary) -> MatchRank? {
        guard summary.mayContainAll(of: querySummary) else { return nil }
        return matchSequence(scalars, initials: initials, against: query)
    }

    func matchCharacters(_ query: [Character]) -> MatchRank? {
        let characters = scalars.compactMap(Unicode.Scalar.init).map(Character.init)
        let initialCharacters = initials.compactMap(Unicode.Scalar.init).map(Character.init)
        return matchSequence(characters, initials: initialCharacters, against: query)
    }
}

private struct UnicodeForm: Sendable {
    private let characters: [Character]
    private let initials: [Character]

    init(lowercased: String) {
        let characters = Array(lowercased)
        var initials: [Character] = []
        var previousWasSpace = true
        for character in characters {
            if character == " " {
                previousWasSpace = true
            } else if previousWasSpace {
                initials.append(character)
                previousWasSpace = false
            }
        }
        self.characters = characters
        self.initials = initials
    }

    func match(_ query: [Character]) -> MatchRank? {
        matchSequence(characters, initials: initials, against: query)
    }
}

private func matchSequence<Element: Equatable>(
    _ elements: [Element],
    initials: [Element],
    against query: [Element]
) -> MatchRank? {
    if elements == query {
        return MatchRank(level: .exact, isFullAcronym: false)
    }
    if elements.count >= query.count, elements.starts(with: query) {
        return MatchRank(level: .prefix, isFullAcronym: false)
    }
    if initials.count >= query.count, initials.starts(with: query) {
        return MatchRank(level: .acronym, isFullAcronym: initials.count == query.count)
    }
    if containsSubarray(elements, query) {
        return MatchRank(level: .substring, isFullAcronym: false)
    }
    if isSubsequence(query, of: elements) {
        return MatchRank(level: .subsequence, isFullAcronym: false)
    }
    return nil
}

private func containsSubarray<Element: Equatable>(_ haystack: [Element], _ needle: [Element]) -> Bool {
    let needleCount = needle.count
    if needleCount == 0 { return true }
    let haystackCount = haystack.count
    guard needleCount <= haystackCount else { return false }
    let first = needle[0]
    let lastStart = haystackCount - needleCount
    var start = 0
    while start <= lastStart {
        if haystack[start] == first {
            var offset = 1
            while offset < needleCount && haystack[start + offset] == needle[offset] {
                offset += 1
            }
            if offset == needleCount { return true }
        }
        start += 1
    }
    return false
}

private func isSubsequence<Element: Equatable>(_ needle: [Element], of haystack: [Element]) -> Bool {
    let needleCount = needle.count
    if needleCount == 0 { return true }
    var needleIndex = 0
    for element in haystack {
        if element == needle[needleIndex] {
            needleIndex += 1
            if needleIndex == needleCount { return true }
        }
    }
    return false
}
