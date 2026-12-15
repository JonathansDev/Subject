import Foundation

/// Reads every String Catalog under a folder and lists each string whose Traditional Chinese
/// (`zh-Hant`, with any region) is missing, empty, new or marked for review.
enum TranslationsCommand {
    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(arguments, valued: [])
        let root = URL(filePath: try options.folder(), directoryHint: .isDirectory)
        var lines: [String] = []
        for file in try Files.list(under: root) where file.relativePath.hasSuffix(".xcstrings") {
            lines.append(contentsOf: try findings(in: file))
        }
        return CommandResult(lines: lines, status: lines.isEmpty ? 0 : 1)
    }

    private static func findings(in file: SourceFile) throws -> [String] {
        let data = try Data(contentsOf: file.url)
        guard
            let catalog = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = catalog["strings"] as? [String: Any]
        else { return ["\(file.relativePath): cannot be read as a String Catalog"] }

        var lines: [String] = []
        for key in strings.keys.sorted() {
            guard let entry = strings[key] as? [String: Any] else { continue }
            if let shouldTranslate = entry["shouldTranslate"] as? Bool, !shouldTranslate { continue }
            let localizations = entry["localizations"] as? [String: Any] ?? [:]
            var units: [[String: Any]] = []
            for (locale, localization) in localizations where locale == "zh-Hant" || locale.hasPrefix("zh-Hant-") {
                units.append(contentsOf: stringUnits(in: localization))
            }
            if units.contains(where: { $0["state"] as? String == "needs_review" }) {
                lines.append("\(file.relativePath): \(key) needs review")
            } else if units.isEmpty || units.contains(where: isUntranslated) {
                lines.append("\(file.relativePath): \(key) has no Traditional Chinese")
            }
        }
        return lines
    }

    private static func isUntranslated(_ unit: [String: Any]) -> Bool {
        let value = unit["value"] as? String ?? ""
        return unit["state"] as? String == "new" || value.isEmpty
    }

    /// Every `stringUnit` below a localization, including those inside plural and device variations.
    private static func stringUnits(in value: Any) -> [[String: Any]] {
        if let array = value as? [Any] {
            return array.flatMap { stringUnits(in: $0) }
        }
        guard let dictionary = value as? [String: Any] else { return [] }
        var units: [[String: Any]] = []
        if let unit = dictionary["stringUnit"] as? [String: Any] { units.append(unit) }
        for (key, child) in dictionary where key != "stringUnit" {
            units.append(contentsOf: stringUnits(in: child))
        }
        return units
    }
}
