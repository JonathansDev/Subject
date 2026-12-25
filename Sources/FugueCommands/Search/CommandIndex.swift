/// A snapshot of the registry that can be searched off the main actor. Retired names are not in it.
public struct CommandIndex: Sendable {
    struct Entry: Sendable {
        let name: String
        let englishTitle: String
        let englishLowercased: String
        let displayTitle: String
        let unavailableReason: String?
        let recentRank: Int?

        init(
            name: String,
            englishTitle: String,
            displayTitle: String,
            unavailableReason: String?,
            recentRank: Int?
        ) {
            self.name = name
            self.englishTitle = englishTitle
            self.englishLowercased = englishTitle.lowercased()
            self.displayTitle = displayTitle
            self.unavailableReason = unavailableReason
            self.recentRank = recentRank
        }
    }

    /// Every command as an empty query lists it, those that can run first. The two title tables have a row
    /// for each, in the same order.
    private let commands: [CommandMatch]
    private let availableCount: Int
    private let englishTitles: TitleTable
    private let localizedTitles: TitleTable

    init(entries: [Entry]) {
        let sorted = entries.sorted { lhs, rhs in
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
        self.commands = sorted.map {
            CommandMatch(name: $0.name, title: $0.displayTitle, level: nil, unavailableReason: $0.unavailableReason)
        }
        self.availableCount = sorted.count(where: { $0.unavailableReason == nil })
        self.englishTitles = TitleTable(lowercased: sorted.map(\.englishLowercased))
        self.localizedTitles = TitleTable(
            lowercased: sorted.map { $0.displayTitle == $0.englishTitle ? nil : $0.displayTitle.lowercased() }
        )
    }

    public func search(_ query: String) -> [CommandMatch] {
        if query.isEmpty {
            return commands
        }

        // The rows and hits below are plain numbers. Only the matches that go out copy a command's texts,
        // each once, because counting the references to those texts costs more than comparing titles.
        let prepared = PreparedQuery(query)
        let bucketCount = MatchRank.bucketCount * 2
        var hits: [(place: Int, bucket: Int, level: MatchLevel)] = []
        hits.reserveCapacity(commands.count)
        var bucketStarts = [Int](repeating: 0, count: bucketCount + 1)
        for place in commands.indices {
            let rank: MatchRank
            switch (englishTitles.match(row: place, prepared), localizedTitles.match(row: place, prepared)) {
            case (let english?, let localized?):
                rank = min(english, localized)
            case (let english?, nil):
                rank = english
            case (nil, let localized?):
                rank = localized
            case (nil, nil):
                continue
            }
            let bucket = (place < availableCount ? 0 : MatchRank.bucketCount) + rank.bucketIndex
            hits.append((place: place, bucket: bucket, level: rank.level))
            bucketStarts[bucket + 1] += 1
        }

        for bucket in 1...bucketCount {
            bucketStarts[bucket] += bucketStarts[bucket - 1]
        }
        var order = [Int](repeating: 0, count: hits.count)
        for (index, hit) in hits.enumerated() {
            order[bucketStarts[hit.bucket]] = index
            bucketStarts[hit.bucket] += 1
        }
        return order.map { index in
            let hit = hits[index]
            let command = commands[hit.place]
            return CommandMatch(
                name: command.name,
                title: command.title,
                level: hit.level,
                unavailableReason: command.unavailableReason
            )
        }
    }
}

private struct MatchRank: Comparable, Sendable {
    static let bucketCount = 6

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

/// Which scalars a text may hold, to pass over most titles without reading them. Exact for ASCII.
private struct ScalarSummary: Sendable {
    private let lowMask: UInt64
    private let highMask: UInt64
    private let minScalar: UInt32
    private let maxScalar: UInt32

    init(_ scalars: [UInt32]) {
        var low: UInt64 = 0
        var high: UInt64 = 0
        var minimum = UInt32.max
        var maximum: UInt32 = 0
        for scalar in scalars {
            let bit = UInt64(scalar & 63)
            if scalar & 64 == 0 {
                low |= 1 &<< bit
            } else {
                high |= 1 &<< bit
            }
            minimum = min(minimum, scalar)
            maximum = max(maximum, scalar)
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

/// True for scalars that always form a standalone grapheme with no canonical decompositions
/// (ASCII excluding CR, plus CJK Unified Ideographs and Extension A).
private func isSimpleScalar(_ value: UInt32) -> Bool {
    (value < 0x80 && value != 0x0D)
        || (value >= 0x4E00 && value <= 0x9FFF)
        || (value >= 0x3400 && value <= 0x4DBF)
}

private func extractSimpleScalars(from lowercased: String) -> [UInt32]? {
    var scalars: [UInt32] = []
    scalars.reserveCapacity(lowercased.utf8.count)
    for scalar in lowercased.unicodeScalars {
        let value = scalar.value
        guard isSimpleScalar(value) else { return nil }
        scalars.append(value)
    }
    return scalars
}

private func makeCharacters(of simpleScalars: ArraySlice<UInt32>) -> [Character] {
    simpleScalars.compactMap(Unicode.Scalar.init).map(Character.init)
}

private struct PreparedQuery {
    /// Nil when a character of the query needs more than comparing single scalars.
    let simple: (scalars: [UInt32], summary: ScalarSummary)?
    let characters: [Character]

    init(_ raw: String) {
        let lowercased = raw.lowercased()
        self.simple = extractSimpleScalars(from: lowercased).map { (scalars: $0, summary: ScalarSummary($0)) }
        self.characters = Array(lowercased)
    }
}

/// One title of every command, prepared for searching. All titles made of simple scalars stand in one
/// array, so going through the rows touches no object of its own for each title.
private struct TitleTable: Sendable {
    private enum Kind {
        /// No title of its own: the localized one is the English one.
        case absent
        /// Simple scalars, all of them ASCII or not.
        case simple(isASCII: Bool)
        /// The place in `characterTitles`.
        case characters(Int)
    }

    private struct Row {
        let kind: Kind
        let summary: ScalarSummary
        let title: Range<Int>
        let initials: Range<Int>
    }

    private var rows: [Row] = []
    /// Each simple title, followed by the first letters of its words.
    private var scalars: [UInt32] = []
    private var characterTitles: [CharacterTitle] = []

    init(lowercased titles: [String?]) {
        rows.reserveCapacity(titles.count)
        for title in titles {
            guard let title else {
                rows.append(Row(kind: .absent, summary: ScalarSummary([]), title: 0..<0, initials: 0..<0))
                continue
            }
            guard let simple = extractSimpleScalars(from: title) else {
                rows.append(
                    Row(
                        kind: .characters(characterTitles.count),
                        summary: ScalarSummary([]),
                        title: 0..<0,
                        initials: 0..<0
                    )
                )
                characterTitles.append(CharacterTitle(Array(title)))
                continue
            }
            let titleStart = scalars.count
            scalars.append(contentsOf: simple)
            let titleEnd = scalars.count
            scalars.append(contentsOf: wordInitials(of: simple, space: 0x20))
            rows.append(
                Row(
                    kind: .simple(isASCII: simple.allSatisfy { $0 < 0x80 }),
                    summary: ScalarSummary(simple),
                    title: titleStart..<titleEnd,
                    initials: titleEnd..<scalars.count
                )
            )
        }
    }

    func match(row place: Int, _ query: PreparedQuery) -> MatchRank? {
        let row = rows[place]
        switch row.kind {
        case .absent:
            return nil
        case .simple(let isASCII):
            if let simple = query.simple {
                guard row.summary.mayContainAll(of: simple.summary) else { return nil }
                return matchSequence(scalars, title: row.title, initials: row.initials, against: simple.scalars)
            }
            guard !isASCII else { return nil }
            return CharacterTitle(makeCharacters(of: scalars[row.title])).match(query.characters)
        case .characters(let index):
            return characterTitles[index].match(query.characters)
        }
    }
}

/// A title with a character that needs more than comparing single scalars.
private struct CharacterTitle: Sendable {
    /// The title, followed by the first letters of its words.
    private let characters: [Character]
    private let titleCount: Int

    init(_ title: [Character]) {
        self.characters = title + wordInitials(of: title, space: " ")
        self.titleCount = title.count
    }

    func match(_ query: [Character]) -> MatchRank? {
        matchSequence(
            characters,
            title: 0..<titleCount,
            initials: titleCount..<characters.count,
            against: query
        )
    }
}

private func wordInitials<Element: Equatable>(of title: [Element], space: Element) -> [Element] {
    var initials: [Element] = []
    var previousWasSpace = true
    for element in title {
        if element == space {
            previousWasSpace = true
        } else if previousWasSpace {
            initials.append(element)
            previousWasSpace = false
        }
    }
    return initials
}

/// Ranks the title at `title` in `elements`, whose words begin with the letters at `initials`.
private func matchSequence<Element: Equatable>(
    _ elements: [Element],
    title: Range<Int>,
    initials: Range<Int>,
    against query: [Element]
) -> MatchRank? {
    if begins(elements, in: title, with: query) {
        return MatchRank(level: title.count == query.count ? .exact : .prefix, isFullAcronym: false)
    }
    if begins(elements, in: initials, with: query) {
        return MatchRank(level: .acronym, isFullAcronym: initials.count == query.count)
    }
    if contains(elements, in: title, query) {
        return MatchRank(level: .substring, isFullAcronym: false)
    }
    if isSubsequence(query, of: elements, in: title) {
        return MatchRank(level: .subsequence, isFullAcronym: false)
    }
    return nil
}

private func begins<Element: Equatable>(_ elements: [Element], in range: Range<Int>, with query: [Element]) -> Bool {
    guard query.count <= range.count else { return false }
    for offset in query.indices where elements[range.lowerBound + offset] != query[offset] {
        return false
    }
    return true
}

private func contains<Element: Equatable>(_ elements: [Element], in range: Range<Int>, _ query: [Element]) -> Bool {
    guard let first = query.first else { return true }
    guard query.count <= range.count else { return false }
    for start in range.lowerBound...(range.upperBound - query.count) where elements[start] == first {
        if begins(elements, in: start..<range.upperBound, with: query) {
            return true
        }
    }
    return false
}

private func isSubsequence<Element: Equatable>(
    _ query: [Element],
    of elements: [Element],
    in range: Range<Int>
) -> Bool {
    var found = 0
    for place in range where found < query.count && elements[place] == query[found] {
        found += 1
    }
    return found == query.count
}
