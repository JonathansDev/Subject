import FugueCheck
import FugueCommands
import Testing

@MainActor
private final class SwitchContext: CommandContext {
    var unavailable: Set<String> = []
}

@MainActor
@Suite struct SearchRules {
    private let registry = CommandRegistry()
    private let context = SwitchContext()

    private func register(_ titles: [String: String], chinese: [String: String] = [:]) throws {
        for (action, title) in titles {
            let name = "Sample.\(action)"
            let translations = chinese[action].map { ["zh-Hant": $0] } ?? [:]
            try registry.register(
                Command(
                    name: name, title: CommandText(title, translations: translations), summary: CommandText("Summary"),
                    agentsMayRun: true,
                    unavailableReason: { context in
                        (context as? SwitchContext)?.unavailable.contains(name) == true
                            ? CommandText("Nothing to do", translations: ["zh-Hant": "沒有事可做"]) : nil
                    },
                    run: { _, _ in .completed(nil) }
                ),
                owner: "Sample"
            )
        }
    }

    private func search(_ query: String, language: String = "en") -> [CommandMatch] {
        registry.language = CommandLanguage(language)
        return registry.index(context: context).search(query)
    }

    private func titles(_ query: String, language: String = "en") -> [String] {
        search(query, language: language).map(\.title)
    }

    private func registerLineCommands() throws {
        try register(
            ["deleteLine": "Delete Line", "duplicateLine": "Duplicate Line", "deleteLastMark": "Delete Last Mark", "undo": "Undo"],
            chinese: ["deleteLine": "刪除整行", "duplicateLine": "複製整行", "deleteLastMark": "刪除最後一個符號", "undo": "復原"]
        )
    }

    // MARK: Rule 7

    @Test func fugueCommandsR7AcronymsThatMatchEveryWordComeFirst() throws {
        try registerLineCommands()
        #expect(titles("dl") == ["Delete Line", "Duplicate Line", "Delete Last Mark"])
        #expect(titles("DL") == titles("dl"))
        #expect(titles("dlm").first == "Delete Last Mark")
    }

    @Test func fugueCommandsR7LettersInOrderAreEnough() throws {
        try registerLineCommands()
        #expect(titles("dline").contains("Delete Line"))
        #expect(search("dline").first?.level == .subsequence)
        #expect(titles("enil").isEmpty)
    }

    @Test func fugueCommandsR7ChineseNamesMatchByCharacter() throws {
        try registerLineCommands()
        #expect(titles("刪除", language: "zh-Hant") == ["刪除最後一個符號", "刪除整行"])
        #expect(search("整行", language: "zh-Hant").map(\.level) == [.substring, .substring])
        #expect(titles("刪行", language: "zh-Hant") == ["刪除整行"])
        #expect(titles("dl", language: "zh-Hant").first == "刪除整行", "the English name works in every language")
        #expect(titles("復原").isEmpty, "a name in a language not in use is not searched")
    }

    @Test func fugueCommandsR7TheFiveLevelsInOrder() throws {
        try register([
            "exact": "Go", "prefix": "Good Night", "acronym": "Get Old", "substring": "Let It Go", "subsequence": "Grab Photo",
        ])
        let matches = search("go")
        #expect(matches.map(\.title) == ["Go", "Good Night", "Get Old", "Let It Go", "Grab Photo"])
        #expect(matches.map(\.level) == [.exact, .prefix, .acronym, .substring, .subsequence])
    }

    @Test func fugueCommandsR7TheBetterOfTwoNamesCounts() throws {
        try register(["save": "Save Everything"], chinese: ["save": "save"])
        #expect(search("save", language: "zh-Hant").map(\.level) == [.exact])
        #expect(search("save", language: "en").map(\.level) == [.prefix])
    }

    @Test func fugueCommandsR7ANameThatBeginsAnotherComesFirst() throws {
        try register(["a": "BBBA", "b": "BBB", "c": "BBC"])
        #expect(titles("bb") == ["BBB", "BBBA", "BBC"])
    }

    @Test func fugueCommandsR7RecentlyRunComesFirstWithinItsLevel() async throws {
        try registerLineCommands()
        _ = await registry.run("Sample.duplicateLine", caller: .user, context: context)
        #expect(titles("dl") == ["Duplicate Line", "Delete Line", "Delete Last Mark"])
        _ = await registry.run("Sample.deleteLine", caller: .agent("Claude"), context: context)
        #expect(titles("dl") == ["Duplicate Line", "Delete Line", "Delete Last Mark"], "an agent's run does not count")
        _ = await registry.run("Sample.deleteLine", caller: .user, context: context)
        #expect(titles("dl") == ["Delete Line", "Duplicate Line", "Delete Last Mark"])
    }

    @Test func fugueCommandsR7AnEmptyQueryListsEverything() throws {
        try registerLineCommands()
        context.unavailable = ["Sample.deleteLine"]
        let matches = search("")
        #expect(matches.map(\.title) == ["Delete Last Mark", "Duplicate Line", "Undo", "Delete Line"])
        #expect(matches.allSatisfy { $0.level == nil })
    }

    /// The level of a query against one name, written straight from rule 7.
    private func expectedLevel(_ query: String, _ title: String) -> MatchLevel? {
        let (query, name) = (query.lowercased(), title.lowercased())
        if name == query { return .exact }
        if name.hasPrefix(query) { return .prefix }
        let initials = String(name.split(separator: " ").compactMap(\.first))
        if initials.hasPrefix(query) { return .acronym }
        if name.contains(query) { return .substring }
        var rest = name[...]
        for letter in query {
            guard let index = rest.firstIndex(of: letter) else { return nil }
            rest = rest[rest.index(after: index)...]
        }
        return .subsequence
    }

    @Test func fugueCommandsR7RandomNamesKeepTheOrderOfLevels() throws {
        var generator = SeededGenerator(seed: 7)
        func word() -> String {
            let length = Int.random(in: 1...4, using: &generator)
            return String((0..<length).map { _ in "abc".randomElement(using: &generator) ?? "a" })
        }
        var names: [String: String] = [:]
        for number in 0..<300 {
            names["c\(number)"] = (0..<Int.random(in: 1...3, using: &generator)).map { _ in word() }.joined(separator: " ")
        }
        try register(names)
        for query in ["a", "ab", "ba", "abc", "cab", "aab"] {
            let matches = search(query)
            let expected = names.values.filter { expectedLevel(query, $0) != nil }.count
            #expect(matches.count == expected, "query \(query), seed 7")
            for match in matches {
                #expect(match.level == expectedLevel(query, match.title), "\(query) against \(match.title), seed 7")
            }
            let levels = matches.compactMap { $0.level?.rawValue }
            #expect(levels == levels.sorted(), "query \(query), seed 7")
        }
    }

    // MARK: Rule 8

    @Test func fugueCommandsR8WhatCannotRunComesLastWithItsReason() throws {
        try registerLineCommands()
        context.unavailable = ["Sample.deleteLine"]
        let matches = search("dl")
        #expect(matches.map(\.title) == ["Duplicate Line", "Delete Last Mark", "Delete Line"])
        #expect(matches.map(\.unavailableReason) == [nil, nil, "Nothing to do"])
        #expect(search("刪除整行", language: "zh-Hant").first?.unavailableReason == "沒有事可做")
    }

    // MARK: Rule 9

    @Test func fugueCommandsR9TheAppMayKeepTheRecentList() async throws {
        try registerLineCommands()
        _ = await registry.run("Sample.undo", caller: .user, context: context)
        _ = await registry.run("Sample.duplicateLine", caller: .user, context: context)
        _ = await registry.run("Sample.undo", caller: .user, context: context)
        #expect(registry.exportRecentCommands() == ["Sample.undo", "Sample.duplicateLine"])

        registry.importRecentCommands(["Sample.deleteLastMark", "Sample.gone"])
        #expect(titles("d").first == "Delete Last Mark")
    }

    @Test func fugueCommandsR9ANewRegistryRemembersNothing() {
        #expect(CommandRegistry().exportRecentCommands().isEmpty)
    }
}
