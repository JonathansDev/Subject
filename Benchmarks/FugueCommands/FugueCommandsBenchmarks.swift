import Foundation
import FugueCheck
import FugueCommands

@MainActor
private final class BenchmarkContext: CommandContext {
    let unavailableNames: Set<String>

    init(unavailableNames: Set<String>) {
        self.unavailableNames = unavailableNames
    }
}

private struct BenchmarkOutcome: Sendable {
    let result: MeasuredResult
    let totalMatches: Int
}

private let englishVerbs: [String] = [
    "Delete", "Duplicate", "Move", "Select", "Toggle", "Format", "Insert", "Replace",
    "Find", "Open", "Close", "Save", "Split", "Merge", "Sort", "Indent",
    "Outdent", "Fold", "Unfold", "Comment", "Copy", "Cut", "Paste", "Undo",
    "Redo", "Show", "Hide", "Focus", "Jump", "Trim", "Wrap", "Align",
]

private let englishModifiers: [String] = [
    "Next", "Previous", "All", "Current", "Selected", "Matching", "Trailing", "Leading",
    "Empty", "Active", "Last", "First", "Upper", "Lower", "Whole", "Inner",
]

private let englishNouns: [String] = [
    "Line", "Word", "Character", "Selection", "File", "Tab", "Window", "Panel",
    "Document", "Bookmark", "Symbol", "Definition", "Reference", "Error", "Warning", "Note",
    "Mark", "Block", "Scope", "Bracket", "Ending", "Case", "Whitespace", "Section",
]

private let chineseVerbs: [String] = [
    "刪除", "複製", "移動", "選取", "切換", "排版", "插入", "取代",
    "尋找", "開啟", "關閉", "儲存", "分割", "合併", "排序", "縮排",
    "折疊", "展開", "註解", "剪下", "貼上", "復原", "重做", "顯示",
]

private let chineseNouns: [String] = [
    "整行", "單字", "字元", "選取範圍", "檔案", "分頁", "視窗", "面板",
    "文件", "書籤", "符號", "定義", "參考", "錯誤", "警告", "筆記",
    "區塊", "括號", "換行", "空白", "段落", "全部", "上一段", "下一段",
]

private let keystrokeQueries: [String] = [
    "d", "dl", "del", "dele", "delet", "delete",
    "dline", "ml", "mlu", "s", "sel", "format",
    "line", "open", "sn", "tr", "tab", "word",
    "刪", "刪除", "刪行", "整行", "選", "選取",
    "復原", "註解", "檔案", "尋找",
]

@MainActor
private func makeBenchmarkIndex(commandCount: Int, seed: UInt64) -> CommandIndex? {
    var generator = SeededGenerator(seed: seed)
    let registry = CommandRegistry()
    var unavailable: Set<String> = []
    var recent: [String] = []

    for index in 0..<commandCount {
        let name = "Bench.c\(index)"
        let verb = englishVerbs[Int.random(in: 0..<englishVerbs.count, using: &generator)]
        let noun = englishNouns[Int.random(in: 0..<englishNouns.count, using: &generator)]
        let includeModifier = Int.random(in: 0..<2, using: &generator) == 0
        let englishTitle: String
        if includeModifier {
            let modifier = englishModifiers[Int.random(in: 0..<englishModifiers.count, using: &generator)]
            englishTitle = "\(verb) \(modifier) \(noun)"
        } else {
            englishTitle = "\(verb) \(noun)"
        }

        let chineseVerb = chineseVerbs[Int.random(in: 0..<chineseVerbs.count, using: &generator)]
        let chineseNoun = chineseNouns[Int.random(in: 0..<chineseNouns.count, using: &generator)]
        let chineseTitle = "\(chineseVerb)\(chineseNoun)"

        if index % 10 == 0 {
            unavailable.insert(name)
        }
        if index < 15 {
            recent.append(name)
        }

        let command = Command(
            name: name,
            title: CommandText(englishTitle, translations: ["zh-Hant": chineseTitle]),
            summary: CommandText("Benchmark command \(index)", translations: ["zh-Hant": "量測指令 \(index)"]),
            unavailableReason: { context in
                guard let benchmarkContext = context as? BenchmarkContext,
                    benchmarkContext.unavailableNames.contains(name)
                else {
                    return nil
                }
                return CommandText("Unavailable now", translations: ["zh-Hant": "目前無法執行"])
            },
            run: { _, _ in .completed(nil) }
        )

        do {
            try registry.register(command, owner: "Bench")
        } catch {
            return nil
        }
    }

    registry.importRecentCommands(recent)
    let context = BenchmarkContext(unavailableNames: unavailable)
    return registry.index(language: "zh-Hant", context: context)
}

private func currentTier() -> CheckTier {
    guard let rawTier = ProcessInfo.processInfo.environment["FUGUE_TIER"],
        let tier = CheckTier(rawValue: rawTier)
    else {
        return .quick
    }
    return tier
}

private func runCounts(for tier: CheckTier) -> (runs: Int, warmUps: Int) {
    switch tier {
    case .quick:
        return (runs: 2_000, warmUps: 200)
    case .merge:
        return (runs: 2_000, warmUps: 100)
    case .complete:
        return (runs: 5_000, warmUps: 200)
    }
}

private func previousMeasurement(rule: String, what: String) -> Double? {
    guard let path = ProcessInfo.processInfo.environment["FUGUE_PREVIOUS_MEASUREMENTS"], !path.isEmpty else {
        return nil
    }
    guard let contents = try? String(contentsOf: URL(filePath: path), encoding: .utf8) else {
        return nil
    }

    let prefix = "\(rule): \(what), "
    let startMarker = "99th percentile "
    let endMarker = " ms over "
    var latest: Double?

    for rawLine in contents.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix(prefix), line.hasSuffix(", passed") else { continue }
        guard let startRange = line.range(of: startMarker),
            let endRange = line.range(of: endMarker, range: startRange.upperBound..<line.endIndex)
        else { continue }
        if let value = Double(line[startRange.upperBound..<endRange.lowerBound]) {
            latest = value
        }
    }

    return latest
}

/// Measures FugueCommands rule 10: searching 1,000 random command names per keystroke within 1 ms.
@MainActor
private func fugueCommandsR10Search() -> BenchmarkOutcome? {
    let rule = "FugueCommands rule 10"
    let what = "search per keystroke"
    let input = "1,000 random commands"
    let targetMilliseconds = 1.0

    guard let index = makeBenchmarkIndex(commandCount: 1_000, seed: 10) else {
        return nil
    }

    let counts = runCounts(for: currentTier())
    let previous = previousMeasurement(rule: rule, what: what)
    var queryOffset = 0
    var totalMatches = 0

    let result = measureTime(
        rule: rule,
        what: what,
        input: input,
        target: targetMilliseconds,
        runs: counts.runs,
        warmUps: counts.warmUps,
        previous: previous
    ) {
        let query = keystrokeQueries[queryOffset]
        queryOffset += 1
        if queryOffset == keystrokeQueries.count {
            queryOffset = 0
        }
        totalMatches &+= index.search(query).count
    }

    return BenchmarkOutcome(result: result, totalMatches: totalMatches)
}

@main
@MainActor
struct FugueCommandsBenchmarks {
    static func main() {
        guard let outcome = fugueCommandsR10Search() else {
            exit(1)
        }
        print(outcome.result.line)
        if let warning = outcome.result.warning {
            print(warning)
        }
        exit(outcome.result.passed && outcome.totalMatches > 0 ? 0 : 1)
    }
}
