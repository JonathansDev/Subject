import FugueCheck
import FugueCommands
import Testing

@MainActor
private final class SearchDetailContext: CommandContext {
    var unavailable: Set<String> = []
}

private func searchConcurrently(index: CommandIndex, queries: [String]) async -> [[CommandMatch]] {
    await withTaskGroup(of: (Int, [CommandMatch]).self) { group in
        for (offset, query) in queries.enumerated() {
            group.addTask {
                (offset, index.search(query))
            }
        }
        var results = Array(repeating: [CommandMatch](), count: queries.count)
        for await (offset, matches) in group {
            results[offset] = matches
        }
        return results
    }
}

@MainActor
@Suite struct SearchDetailTests {
    private let registry = CommandRegistry()
    private let context = SearchDetailContext()

    private func register(
        _ action: String,
        english: String,
        translations: [String: String] = [:],
        agentsMayRun: Bool = true
    ) throws {
        let name = "Sample.\(action)"
        try registry.register(
            Command(
                name: name,
                title: CommandText(english, translations: translations),
                summary: CommandText("Summary"),
                agentsMayRun: agentsMayRun,
                unavailableReason: { context in
                    guard (context as? SearchDetailContext)?.unavailable.contains(name) == true else { return nil }
                    return CommandText("Cannot run", translations: ["zh-Hant": "現在不能執行"])
                },
                run: { _, _ in .completed(nil) }
            ),
            owner: "Sample"
        )
    }

    private func search(_ query: String, language: String = "en") -> [CommandMatch] {
        registry.language = CommandLanguage(language)
        return registry.index(context: context).search(query)
    }

    @Test func nonInitialWordLettersDoNotQualifyAsAcronym() throws {
        try register("deleteLastMark", english: "Delete Last Mark")
        try register("listMethods", english: "List Methods")
        try register("filmGrain", english: "Film Grain")
        try register("undo", english: "Undo")

        let matches = search("lm")
        #expect(matches.map(\.title) == ["List Methods", "Film Grain", "Delete Last Mark"])
        #expect(matches.map(\.level) == [.acronym, .substring, .subsequence])

        let singleLetter = search("u")
        #expect(singleLetter.map(\.title) == ["Undo"])
        #expect(singleLetter.map(\.level) == [.prefix])
    }

    @Test func repeatedLettersRequireMatchingCountInTitle() throws {
        try register("deleteLine", english: "Delete Line")

        #expect(search("ee").map(\.level) == [.subsequence])
        #expect(search("eee").map(\.level) == [.subsequence])
        #expect(search("eeee").map(\.level) == [.subsequence])
        #expect(search("eeeee").isEmpty)
        #expect(search("dd").isEmpty)
        #expect(search("delete line extra").isEmpty)
    }

    @Test func unicodeAndSupplementaryCharactersMatchAcrossLevels() throws {
        try register("han", english: "Open Han", translations: ["zh-Hant": "編輯𠮷檔"])
        try register("cafe", english: "Café Mode", translations: ["zh-Hant": "咖啡模式"])

        #expect(search("編輯𠮷檔", language: "zh-Hant").map(\.level) == [.exact])
        #expect(search("編輯", language: "zh-Hant").map(\.level) == [.prefix])
        #expect(search("𠮷", language: "zh-Hant").map(\.level) == [.substring])
        #expect(search("編檔", language: "zh-Hant").map(\.level) == [.subsequence])
        #expect(search("CAFÉ MODE", language: "en").map(\.level) == [.exact])
        #expect(search("café", language: "en").map(\.level) == [.prefix])
        #expect(search("編輯", language: "ja").isEmpty)
    }

    @Test func bilingualTieBreakingUsesEnglishTitleOrder() throws {
        try register("alpha", english: "Alpha Action", translations: ["zh-Hant": "測試乙"])
        try register("beta", english: "Beta Action", translations: ["zh-Hant": "測試甲"])
        try register("alphaLong", english: "Alpha Action Plus", translations: ["zh-Hant": "測試丙"])

        let chineseMatches = search("測試", language: "zh-Hant")
        #expect(chineseMatches.map(\.title) == ["測試乙", "測試丙", "測試甲"])
        #expect(chineseMatches.map(\.level) == [.prefix, .prefix, .prefix])
    }

    @Test func unavailableCommandsStillSortByLevelWithinTail() throws {
        try register("availableSub", english: "Grab Photo")
        try register("unavailableExact", english: "Go")
        try register("unavailablePrefix", english: "Good Night")
        try register("unavailableAcronym", english: "Get Old")

        context.unavailable = ["Sample.unavailableExact", "Sample.unavailablePrefix", "Sample.unavailableAcronym"]

        let matches = search("go")
        #expect(matches.map(\.title) == ["Grab Photo", "Go", "Good Night", "Get Old"])
        #expect(matches.map(\.level) == [.subsequence, .exact, .prefix, .acronym])
        #expect(matches.map(\.unavailableReason) == [nil, "Cannot run", "Cannot run", "Cannot run"])
    }

    @Test func snapshotRemainsImmutableAndSupportsConcurrentOffMainActorSearch() async throws {
        try register("deleteLine", english: "Delete Line", translations: ["zh-Hant": "刪除整行"])
        try register("duplicateLine", english: "Duplicate Line", translations: ["zh-Hant": "複製整行"])
        try register("undo", english: "Undo", translations: ["zh-Hant": "復原"])

        registry.language = CommandLanguage("zh-Hant")
        let snapshot = registry.index(context: context)
        let queries = ["", "dl", "刪除", "dline", "undo", "missing"]
        let baseline = queries.map { snapshot.search($0) }

        registry.language = .english
        try register("deleteWord", english: "Delete Word", translations: ["zh-Hant": "刪除單字"])
        registry.unregister("Sample.undo")
        context.unavailable = ["Sample.deleteLine"]
        _ = await registry.run("Sample.duplicateLine", caller: .user, context: context)

        let concurrentResults = await searchConcurrently(index: snapshot, queries: queries)
        #expect(concurrentResults == baseline)

        registry.language = CommandLanguage("zh-Hant")
        let updatedTitles = registry.index(context: context).search("dl").map(\.title)
        #expect(updatedTitles == ["複製整行", "刪除單字", "刪除整行"])
    }

    @Test func recentCommandsRoundTripAcrossRegistriesAndClearOnEmptyImport() async throws {
        try register("deleteLine", english: "Delete Line")
        try register("duplicateLine", english: "Duplicate Line")
        try register("deleteLastMark", english: "Delete Last Mark")

        _ = await registry.run("Sample.deleteLine", caller: .user, context: context)
        _ = await registry.run("Sample.duplicateLine", caller: .user, context: context)
        _ = await registry.run("Sample.deleteLine", caller: .user, context: context)
        let exported = registry.exportRecentCommands()
        #expect(exported == ["Sample.deleteLine", "Sample.duplicateLine"])

        let secondRegistry = CommandRegistry()
        for (action, title) in [
            ("deleteLine", "Delete Line"), ("duplicateLine", "Duplicate Line"), ("deleteLastMark", "Delete Last Mark"),
        ] {
            try secondRegistry.register(
                Command(
                    name: "Sample.\(action)",
                    title: CommandText(title),
                    summary: CommandText("Summary"),
                    run: { _, _ in .completed(nil) }
                ),
                owner: "Sample"
            )
        }
        secondRegistry.importRecentCommands(exported)
        #expect(secondRegistry.exportRecentCommands() == exported)
        #expect(
            secondRegistry.index(context: context).search("dl").map(\.title)
                == ["Delete Line", "Duplicate Line", "Delete Last Mark"]
        )

        secondRegistry.importRecentCommands(["Sample.duplicateLine"])
        #expect(
            secondRegistry.index(context: context).search("dl").map(\.title)
                == ["Duplicate Line", "Delete Line", "Delete Last Mark"]
        )

        secondRegistry.importRecentCommands([])
        #expect(secondRegistry.exportRecentCommands().isEmpty)
        #expect(
            secondRegistry.index(context: context).search("dl").map(\.title)
                == ["Delete Line", "Duplicate Line", "Delete Last Mark"]
        )
    }

    @Test func seededPropertyCheckHoldsSearchInvariants() throws {
        let fixedSeeds: [UInt64] = [11, 22, 33, 44, 55, 66, 77, 88]
        let words = ["alpha", "beta", "gamma", "delta", "line", "mark", "open", "save"]
        let queries = ["", "a", "ab", "al", "lo", "ga", "open", "ae", "zz"]

        for seed in fixedSeeds {
            var generator = SeededGenerator(seed: seed)
            let localRegistry = CommandRegistry()
            let localContext = SearchDetailContext()
            var activeNames: Set<String> = []
            var recentNames: [String] = []

            for index in 0..<60 {
                let name = "Prop.c\(index)"
                activeNames.insert(name)
                let wordCount = Int.random(in: 1...3, using: &generator)
                let title = (0..<wordCount)
                    .map { _ in words[Int.random(in: 0..<words.count, using: &generator)] }
                    .joined(separator: " ")

                if Int.random(in: 0..<4, using: &generator) == 0 {
                    localContext.unavailable.insert(name)
                }
                if Int.random(in: 0..<6, using: &generator) == 0 {
                    recentNames.append(name)
                }

                try localRegistry.register(
                    Command(
                        name: name,
                        title: CommandText(title),
                        summary: CommandText("Summary"),
                        unavailableReason: { ctx in
                            (ctx as? SearchDetailContext)?.unavailable.contains(name) == true
                                ? CommandText("Unavailable") : nil
                        },
                        run: { _, _ in .completed(nil) }
                    ),
                    owner: "Prop"
                )
            }

            try localRegistry.retire("Prop.legacyAlias", replacedBy: "Prop.c0")
            localRegistry.importRecentCommands(recentNames)
            let index = localRegistry.index(context: localContext)

            let allMatches = index.search("")
            #expect(allMatches.count == activeNames.count, "empty query completeness, seed \(seed)")
            #expect(Set(allMatches.map(\.name)) == activeNames, "empty query active set, seed \(seed)")
            #expect(allMatches.allSatisfy { $0.level == nil }, "empty query nil levels, seed \(seed)")

            for query in queries {
                let firstPass = index.search(query)
                let secondPass = index.search(query)
                #expect(firstPass == secondPass, "determinism for '\(query)', seed \(seed)")

                if !query.isEmpty {
                    let upperPass = index.search(query.uppercased())
                    #expect(firstPass == upperPass, "case insensitivity for '\(query)', seed \(seed)")
                }

                let names = firstPass.map(\.name)
                #expect(Set(names).count == names.count, "no duplicates for '\(query)', seed \(seed)")
                #expect(!names.contains("Prop.legacyAlias"), "retired alias excluded for '\(query)', seed \(seed)")

                let availableFlags = firstPass.map { $0.unavailableReason != nil }
                let firstUnavailableIndex = availableFlags.firstIndex(of: true) ?? availableFlags.endIndex
                let tailAllUnavailable = availableFlags[firstUnavailableIndex...].allSatisfy { $0 }
                #expect(tailAllUnavailable, "availability partition for '\(query)', seed \(seed)")

                if !query.isEmpty {
                    let availableLevels = firstPass[..<firstUnavailableIndex].compactMap { $0.level?.rawValue }
                    let unavailableLevels = firstPass[firstUnavailableIndex...].compactMap { $0.level?.rawValue }
                    #expect(availableLevels.count == firstUnavailableIndex, "non-nil available levels, seed \(seed)")
                    #expect(
                        unavailableLevels.count == firstPass.count - firstUnavailableIndex,
                        "non-nil unavailable levels, seed \(seed)"
                    )
                    #expect(availableLevels == availableLevels.sorted(), "available level order for '\(query)', seed \(seed)")
                    #expect(
                        unavailableLevels == unavailableLevels.sorted(),
                        "unavailable level order for '\(query)', seed \(seed)"
                    )
                }
            }
        }
    }

    /// Where `query` puts a title in the list, best first, read character by character with nothing skipped.
    private func plainRank(of query: String, in title: String) -> Int? {
        let title = Array(title.lowercased())
        let query = Array(query.lowercased())
        let initials = title.split(separator: " ").compactMap(\.first)
        if title == query { return 0 }
        if title.starts(with: query) { return 1 }
        if initials.starts(with: query) { return initials.count == query.count ? 2 : 3 }
        if title.indices.contains(where: { title[$0...].starts(with: query) }) { return 4 }
        var rest = query[...]
        for character in title where character == rest.first { rest.removeFirst() }
        return rest.isEmpty ? 5 : nil
    }

    @Test func everyKindOfTitleRanksAsReadCharacterByCharacter() throws {
        let englishWords = ["Open", "Line", "Last", "Mark", "Café", "e\u{0301}tude", "Go"]
        // ASCII, common Chinese and every other character take different ways through the index.
        let chineseWords = ["刪除", "整行", "豈", "𠮷檔", "open", "Ω"]
        let levels: [MatchLevel] = [.exact, .prefix, .acronym, .acronym, .substring, .subsequence]
        let queries = [
            "o", "l", "li", "ol", "lm", "open", "open line", "nk", "oe", "é", "café", "e", "刪", "刪除", "除整", "刪行",
            "豈", "\u{F900}", "𠮷", "ω", "整 o", "zz", " ",
        ]
        var generator = SeededGenerator(seed: 77)
        var titles: [String: (english: String, localized: String)] = [:]

        for index in 0..<200 {
            let english = (0..<Int.random(in: 1...3, using: &generator))
                .map { _ in englishWords[Int.random(in: 0..<englishWords.count, using: &generator)] }
                .joined(separator: " ")
            let chinese = (0..<Int.random(in: 1...3, using: &generator))
                .map { _ in chineseWords[Int.random(in: 0..<chineseWords.count, using: &generator)] }
                .joined(separator: index.isMultiple(of: 2) ? "" : " ")
            let isTranslated = !index.isMultiple(of: 5)
            try register("c\(index)", english: english, translations: isTranslated ? ["zh-Hant": chinese] : [:])
            titles["Sample.c\(index)"] = (english: english, localized: isTranslated ? chinese : english)
            if index.isMultiple(of: 7) { context.unavailable.insert("Sample.c\(index)") }
        }

        let all = search("", language: "zh-Hant")
        #expect(all.count == 200)
        for query in queries {
            var ranked: [(rank: Int, match: CommandMatch)] = []
            for command in all {
                let title = try #require(titles[command.name])
                let ranks = [title.english, title.localized].compactMap { plainRank(of: query, in: $0) }
                guard let best = ranks.min() else { continue }
                let match = CommandMatch(
                    name: command.name,
                    title: command.title,
                    level: levels[best],
                    unavailableReason: command.unavailableReason
                )
                ranked.append((rank: command.unavailableReason == nil ? best : best + 6, match: match))
            }
            var expected: [CommandMatch] = []
            for rank in 0..<12 {
                for entry in ranked where entry.rank == rank { expected.append(entry.match) }
            }
            #expect(search(query, language: "zh-Hant") == expected, "query '\(query)'")
        }
    }
}
