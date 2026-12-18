import Foundation

/// A rule test's name: a spec name with its first letter lowercased, one or more `R<n>`, then a
/// capitalized description (`fugueTextR3R4RoundTrip`).
struct RuleTestName: Equatable {
    /// The spec name with its first letter capitalized, as `Coverage/Rules.txt` writes it.
    let spec: String
    let rules: [Int]

    /// "FugueText rule 3" or "FugueText rules 3, 4".
    var ruleLabel: String {
        let noun = rules.count == 1 ? "rule" : "rules"
        return "\(spec) \(noun) \(rules.map(String.init).joined(separator: ", "))"
    }

    /// "FugueText rule 3 failed" or "FugueText rules 3, 4 failed".
    var failedLine: String {
        "\(ruleLabel) failed"
    }

    init?(_ name: String) {
        let characters = Array(name)
        guard let first = characters.first, first.isASCII, first.isLowercase else { return nil }
        var firstRule: Int?
        var index = 1
        while index + 1 < characters.count {
            if characters[index] == "R", Self.isDigit(characters[index + 1]) {
                firstRule = index
                break
            }
            index += 1
        }
        guard let boundary = firstRule else { return nil }

        var numbers: [Int] = []
        index = boundary
        while index + 1 < characters.count, characters[index] == "R", Self.isDigit(characters[index + 1]) {
            index += 1
            var digits = ""
            while index < characters.count, Self.isDigit(characters[index]) {
                digits.append(characters[index])
                index += 1
            }
            guard let number = Int(digits) else { return nil }
            numbers.append(number)
        }
        guard index < characters.count, characters[index].isASCII, characters[index].isUppercase else { return nil }
        spec = first.uppercased() + String(characters[1..<boundary])
        rules = numbers
    }

    private static let modifiers: Set<String> = [
        "private", "fileprivate", "internal", "package", "public", "static", "final", "nonisolated", "mutating",
        "override",
    ]

    /// The names of the functions a Swift source declares, one declaration per line. Text that only
    /// mentions `func` inside a string, such as a made-up test file, does not count.
    static func functionNames(in source: String) -> [String] {
        var names: [String] = []
        for line in Files.lines(of: source) {
            guard let keyword = line.range(of: "func ") else { continue }
            let prefix = line[..<keyword.lowerBound].trimmingCharacters(in: .whitespaces)
            let isDeclaration =
                prefix.isEmpty || prefix.hasPrefix("@Test")
                || prefix.split(separator: " ").allSatisfy { modifiers.contains(String($0)) || $0.hasPrefix("@") }
            guard isDeclaration else { continue }
            let name = line[keyword.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if !name.isEmpty { names.append(String(name)) }
        }
        return names
    }

    private static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }
}
