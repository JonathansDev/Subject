import Foundation

/// Combines `FugueMutate run` JSON Lines results across macOS generations, checks `Equivalent.txt`,
/// and prints the public summary (and unsealed survivor details).
enum MutationReportCommand {
    private static let categories: Set<String> = [
        "speed", "same", "unreachable", "redundant", "unpromised",
    ]

    private enum MutantOutcome: String, Codable {
        case caught
        case survived
        case notCompiled
        case notRun

        var severity: Int {
            switch self {
            case .caught: 0
            case .notCompiled: 1
            case .notRun: 2
            case .survived: 3
            }
        }
    }

    private struct MutantResultLine: Codable {
        let number: Int
        let id: String
        let path: String
        let line: Int
        let column: Int
        let function: String
        let kind: String
        let original: String
        let statement: String
        let compiles: Bool?
        let generation: String
        let result: MutantOutcome
        let tests: [String]
        let caughtBy: String?
        let timedOut: Bool?
        let seconds: Double
        let key: String
    }

    private struct CombinedMutant {
        let id: String
        let path: String
        let line: Int
        let column: Int
        let kind: String
        let statement: String
        var outcomesByGeneration: [String: MutantOutcome]
        var tests: Set<String>

        func combinedOutcome(generations: Set<String>) -> MutantOutcome {
            var worst: MutantOutcome = .caught
            for generation in generations {
                let outcome = outcomesByGeneration[generation] ?? .notRun
                if outcome.severity > worst.severity {
                    worst = outcome
                }
            }
            return worst
        }
    }

    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(
            arguments,
            valued: ["--module", "--equivalent"],
            multiValued: ["--results"],
            flagged: ["--gate", "--sealed"]
        )
        let module = try options.one("--module")
        let resultPaths = try options.atLeastOne("--results")
        let equivalentPath = try options.one("--equivalent")
        let isGate = options.flags.contains("--gate")
        let isSealed = options.flags.contains("--sealed")

        let decoder = JSONDecoder()
        var decodeErrors: [String] = []
        var generations: Set<String> = []
        var mutantsByID: [String: CombinedMutant] = [:]

        for path in resultPaths {
            let text = try readText(path, sealedFallback: "cannot read a results file", isSealed: isSealed)
            let displayName = URL(filePath: path).lastPathComponent
            for (index, rawLine) in Files.lines(of: text).enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                do {
                    let row = try decoder.decode(MutantResultLine.self, from: Data(trimmed.utf8))
                    generations.insert(row.generation)
                    if var existing = mutantsByID[row.id] {
                        if let previous = existing.outcomesByGeneration[row.generation] {
                            if row.result.severity > previous.severity {
                                existing.outcomesByGeneration[row.generation] = row.result
                            }
                        } else {
                            existing.outcomesByGeneration[row.generation] = row.result
                        }
                        existing.tests.formUnion(row.tests)
                        mutantsByID[row.id] = existing
                    } else {
                        mutantsByID[row.id] = CombinedMutant(
                            id: row.id,
                            path: row.path,
                            line: row.line,
                            column: row.column,
                            kind: row.kind,
                            statement: row.statement,
                            outcomesByGeneration: [row.generation: row.result],
                            tests: Set(row.tests)
                        )
                    }
                } catch {
                    let lineNumber = index + 1
                    if isSealed {
                        decodeErrors.append("results:\(lineNumber): cannot read result")
                    } else {
                        decodeErrors.append("\(displayName):\(lineNumber): cannot read result")
                    }
                }
            }
        }

        if !decodeErrors.isEmpty {
            return CommandResult(lines: decodeErrors, status: 1)
        }

        let equivalentText = try readText(
            equivalentPath, sealedFallback: "cannot read Equivalent.txt", isSealed: isSealed
        )
        var equivalentIDs: Set<String> = []
        var wrongEntries: [(line: Int, message: String)] = []
        for (index, rawLine) in Files.lines(of: equivalentText).enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let lineNumber = index + 1
            guard let entry = parseEquivalentLine(trimmed) else {
                wrongEntries.append((line: lineNumber, message: "not in its form"))
                continue
            }
            guard categories.contains(entry.category) else {
                wrongEntries.append((line: lineNumber, message: "unknown category \(entry.category)"))
                continue
            }
            guard let mutant = mutantsByID[entry.id] else {
                wrongEntries.append((line: lineNumber, message: "no mutant \(entry.id)"))
                continue
            }
            guard mutant.statement == entry.statement else {
                wrongEntries.append((line: lineNumber, message: "the statement of \(entry.id) has changed"))
                continue
            }
            equivalentIDs.insert(entry.id)
        }

        let placed = mutantsByID.count
        var caught = 0
        var equivalent = 0
        var survivedMutants: [CombinedMutant] = []
        var notCompiled = 0
        var notRun = 0
        var survivorRules: Set<Int> = []

        for mutant in mutantsByID.values {
            switch mutant.combinedOutcome(generations: generations) {
            case .caught:
                caught += 1
            case .notCompiled:
                notCompiled += 1
            case .notRun:
                notRun += 1
            case .survived:
                if equivalentIDs.contains(mutant.id) {
                    equivalent += 1
                } else {
                    survivedMutants.append(mutant)
                    for testID in mutant.tests {
                        let baseName = testFunctionName(from: testID)
                        if let rule = RuleTestName(baseName), rule.spec == module {
                            survivorRules.formUnion(rule.rules)
                        }
                    }
                }
            }
        }

        survivedMutants.sort { lhs, rhs in
            if lhs.path != rhs.path { return lhs.path < rhs.path }
            if lhs.line != rhs.line { return lhs.line < rhs.line }
            if lhs.column != rhs.column { return lhs.column < rhs.column }
            return lhs.id < rhs.id
        }

        let survived = survivedMutants.count
        let rulesText =
            survivorRules.isEmpty
            ? "none"
            : survivorRules.sorted().map(String.init).joined(separator: ", ")

        var lines: [String] = [
            "\(module) mutation testing: placed \(placed), caught \(caught), equivalent \(equivalent), "
                + "survived \(survived), did not compile \(notCompiled), not run \(notRun); "
                + "rules at survivors: \(rulesText)"
        ]

        if isSealed {
            if !wrongEntries.isEmpty {
                lines.append("Equivalent.txt: \(wrongEntries.count) wrong entries")
            }
        } else {
            for mutant in survivedMutants {
                lines.append("\(mutant.path):\(mutant.line):\(mutant.column): \(mutant.kind) survived, mutant \(mutant.id)")
            }
            for entry in wrongEntries {
                lines.append("Equivalent.txt:\(entry.line): \(entry.message)")
            }
        }

        let tooManyDidNotCompile = notCompiled * 10 > placed
        let failed =
            tooManyDidNotCompile
            || !wrongEntries.isEmpty
            || (isGate && (survived > 0 || notRun > 0))
        return CommandResult(lines: lines, status: failed ? 1 : 0)
    }

    private static func readText(_ path: String, sealedFallback: String, isSealed: Bool) throws -> String {
        do {
            return try String(contentsOf: URL(filePath: path), encoding: .utf8)
        } catch {
            if isSealed {
                throw ToolError(sealedFallback)
            }
            throw ToolError("cannot read \(path): \(error.localizedDescription)")
        }
    }

    private static func parseEquivalentLine(
        _ trimmed: String
    ) -> (id: String, category: String, statement: String, reason: String)? {
        var cursor = trimmed.startIndex
        func nextToken() -> String? {
            while cursor < trimmed.endIndex && trimmed[cursor].isWhitespace {
                cursor = trimmed.index(after: cursor)
            }
            guard cursor < trimmed.endIndex else { return nil }
            let start = cursor
            while cursor < trimmed.endIndex && !trimmed[cursor].isWhitespace {
                cursor = trimmed.index(after: cursor)
            }
            return String(trimmed[start..<cursor])
        }

        guard let id = nextToken(),
            let category = nextToken(),
            let statement = nextToken()
        else { return nil }

        while cursor < trimmed.endIndex && trimmed[cursor].isWhitespace {
            cursor = trimmed.index(after: cursor)
        }
        guard cursor < trimmed.endIndex else { return nil }
        let reason = String(trimmed[cursor...])
        return (id, category, statement, reason)
    }

    private static func testFunctionName(from testID: String) -> String {
        let afterSlash = testID.lastIndex(of: "/").map { testID[testID.index(after: $0)...] } ?? testID[...]
        return String(afterSlash.prefix { $0 != "(" })
    }
}
