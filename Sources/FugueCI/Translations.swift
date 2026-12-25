import Foundation

/// Checks that a framework module holds English only: no translation files, no `CommandText(…)`
/// with a `translations:` argument, and no `CommandText(…)` sentence built with `\(…)` or `+`.
enum TranslationsCommand {
    private static let translationExtensions: Set<String> = [
        "xcstrings", "strings", "stringsdict", "loctable",
    ]

    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(arguments, valued: [])
        let root = URL(filePath: try options.folder(), directoryHint: .isDirectory)
        var lines: [String] = []
        for file in try Files.list(under: root) {
            if isTranslationFile(relativePath: file.relativePath) {
                lines.append("\(file.relativePath): a translation file")
            } else if file.relativePath.hasSuffix(".swift") {
                let source = try Files.text(of: file.url)
                for call in CommandTextScanner.scan(source) {
                    if call.hasTranslationsArgument {
                        lines.append("\(file.relativePath):\(call.line): a text with translations")
                    }
                    if call.isBuiltFromParts {
                        lines.append("\(file.relativePath):\(call.line): a text built from parts")
                    }
                }
            }
        }
        return CommandResult(lines: lines, status: lines.isEmpty ? 0 : 1)
    }

    private static func isTranslationFile(relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/")
        if components.dropLast().contains(where: { $0.hasSuffix(".lproj") }) {
            return true
        }
        guard let last = components.last, let dot = last.lastIndex(of: ".") else {
            return false
        }
        let ext = last[last.index(after: dot)...].lowercased()
        return translationExtensions.contains(ext)
    }
}

/// Checks that every String Catalog under a tables folder keeps only sentences present in a
/// `CommandText("…")` call under the framework folder.
enum TablesCommand {
    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(arguments, valued: ["--framework"])
        let tablesRoot = URL(filePath: try options.folder(), directoryHint: .isDirectory)
        let frameworkRoot = URL(filePath: try options.one("--framework"), directoryHint: .isDirectory)

        var frameworkSentences: Set<String> = []
        for file in try Files.list(under: frameworkRoot) where file.relativePath.hasSuffix(".swift") {
            let source = try Files.text(of: file.url)
            for call in CommandTextScanner.scan(source) {
                if let sentence = call.plainSentence {
                    frameworkSentences.insert(sentence)
                }
            }
        }

        var lines: [String] = []
        for file in try Files.listIfPresent(under: tablesRoot) where file.relativePath.hasSuffix(".xcstrings") {
            lines.append(contentsOf: try staleKeys(in: file, allowed: frameworkSentences))
        }
        return CommandResult(lines: lines, status: lines.isEmpty ? 0 : 1)
    }

    private static func staleKeys(in file: SourceFile, allowed: Set<String>) throws -> [String] {
        let data = try Data(contentsOf: file.url)
        guard
            let catalog = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = catalog["strings"] as? [String: Any]
        else {
            return ["\(file.relativePath): cannot be read as a String Catalog"]
        }

        var lines: [String] = []
        for key in strings.keys.sorted() where !allowed.contains(key) {
            lines.append("\(file.relativePath): \(key) is not in the framework")
        }
        return lines
    }
}

/// Scans Swift source code for `CommandText(…)` calls, handling line/nested-block comments,
/// plain/raw/multi-line string literals (with escapes and interpolations), and nested brackets.
enum CommandTextScanner {
    struct Call: Equatable {
        let line: Int
        let plainSentence: String?
        let hasTranslationsArgument: Bool
        let isBuiltFromParts: Bool
    }

    private enum Token {
        case identifier(String, line: Int)
        case stringLiteral(value: String, hasInterpolation: Bool, line: Int)
        case punctuation(Unicode.Scalar, line: Int)
    }

    private static let declarationKeywords: Set<String> = [
        "struct", "class", "enum", "protocol", "typealias", "func", "extension",
    ]

    static func scan(_ source: String) -> [Call] {
        var lexer = Lexer(source)
        let tokens = lexer.tokenize()
        var calls: [Call] = []

        var index = 0
        while index < tokens.count {
            guard case .identifier("CommandText", let callLine) = tokens[index] else {
                index += 1
                continue
            }

            if index > 0, case .identifier(let previous, _) = tokens[index - 1],
                declarationKeywords.contains(previous)
            {
                index += 1
                continue
            }

            var openIndex = index + 1
            if openIndex + 1 < tokens.count,
                case .punctuation(".", _) = tokens[openIndex],
                case .identifier("init", _) = tokens[openIndex + 1]
            {
                openIndex += 2
            }

            guard openIndex < tokens.count, case .punctuation("(", _) = tokens[openIndex] else {
                index += 1
                continue
            }

            guard let arguments = parseArgumentList(in: tokens, from: openIndex + 1) else {
                index += 1
                continue
            }

            calls.append(analyzeCall(line: callLine, arguments: arguments))
            index += 1
        }

        return calls
    }

    private static func parseArgumentList(in tokens: [Token], from start: Int) -> [ArraySlice<Token>]? {
        var arguments: [ArraySlice<Token>] = []
        var argStart = start
        var depth = 0
        var cursor = start

        while cursor < tokens.count {
            if case .punctuation(let scalar, _) = tokens[cursor] {
                switch scalar {
                case "(", "[", "{":
                    depth += 1
                case ")", "]", "}":
                    if depth == 0 {
                        guard scalar == ")" else { return nil }
                        if cursor > argStart || !arguments.isEmpty {
                            arguments.append(tokens[argStart..<cursor])
                        }
                        return arguments
                    }
                    depth -= 1
                case "," where depth == 0:
                    arguments.append(tokens[argStart..<cursor])
                    argStart = cursor + 1
                default:
                    break
                }
            }
            cursor += 1
        }
        return nil
    }

    private static func analyzeCall(line: Int, arguments: [ArraySlice<Token>]) -> Call {
        var hasTranslations = false
        for arg in arguments {
            let start = arg.startIndex
            if arg.count >= 2,
                case .identifier("translations", _) = arg[start],
                case .punctuation(":", _) = arg[arg.index(after: start)]
            {
                hasTranslations = true
                break
            }
        }

        guard let firstArg = arguments.first, !firstArg.isEmpty else {
            return Call(
                line: line,
                plainSentence: nil,
                hasTranslationsArgument: hasTranslations,
                isBuiltFromParts: false
            )
        }

        let expr: ArraySlice<Token>
        let firstStart = firstArg.startIndex
        if firstArg.count >= 2,
            case .identifier(_, _) = firstArg[firstStart],
            case .punctuation(":", _) = firstArg[firstArg.index(after: firstStart)]
        {
            expr = firstArg[firstArg.index(firstStart, offsetBy: 2)...]
        } else {
            expr = firstArg
        }

        if expr.count == 1, case .stringLiteral(let value, let hasInterpolation, _) = expr[expr.startIndex] {
            return Call(
                line: line,
                plainSentence: hasInterpolation ? nil : value,
                hasTranslationsArgument: hasTranslations,
                isBuiltFromParts: hasInterpolation
            )
        }

        var builtFromParts = false
        var depth = 0
        for token in expr {
            switch token {
            case .punctuation(let scalar, _):
                if scalar == "(" || scalar == "[" || scalar == "{" {
                    depth += 1
                } else if scalar == ")" || scalar == "]" || scalar == "}" {
                    if depth > 0 { depth -= 1 }
                } else if scalar == "+" && depth == 0 {
                    builtFromParts = true
                }
            case .stringLiteral(_, let hasInterpolation, _):
                if hasInterpolation && depth == 0 {
                    builtFromParts = true
                }
            case .identifier(_, _):
                break
            }
        }

        return Call(
            line: line,
            plainSentence: nil,
            hasTranslationsArgument: hasTranslations,
            isBuiltFromParts: builtFromParts
        )
    }

    // MARK: Swift Lexer

    private struct Lexer {
        private let scalars: [Unicode.Scalar]
        private var index = 0
        private var line = 1

        init(_ source: String) {
            self.scalars = Array(source.unicodeScalars)
        }

        mutating func tokenize() -> [Token] {
            var tokens: [Token] = []
            while index < scalars.count {
                let scalar = scalars[index]

                if scalar == " " || scalar == "\t" {
                    index += 1
                    continue
                }
                if scalar == "\n" || scalar == "\r" {
                    advanceNewline()
                    continue
                }

                // Line comment `//...`
                if scalar == "/" && peek(1) == "/" {
                    skipLineComment()
                    continue
                }
                // Nested block comment `/*...*/`
                if scalar == "/" && peek(1) == "*" {
                    skipBlockComment()
                    continue
                }

                // String literal (plain, multi-line, raw, raw multi-line)
                if scalar == "\"" {
                    tokens.append(scanStringLiteral(pounds: 0))
                    continue
                }
                if scalar == "#" {
                    var pounds = 0
                    while peek(pounds) == "#" {
                        pounds += 1
                    }
                    if peek(pounds) == "\"" {
                        index += pounds
                        tokens.append(scanStringLiteral(pounds: pounds))
                        continue
                    }
                    tokens.append(.punctuation("#", line: line))
                    index += 1
                    continue
                }

                // Identifier
                if isIdentifierStart(scalar) {
                    let startLine = line
                    let start = index
                    index += 1
                    while index < scalars.count && isIdentifierContinue(scalars[index]) {
                        index += 1
                    }
                    let text = String(String.UnicodeScalarView(scalars[start..<index]))
                    tokens.append(.identifier(text, line: startLine))
                    continue
                }

                tokens.append(.punctuation(scalar, line: line))
                index += 1
            }
            return tokens
        }

        private func peek(_ offset: Int) -> Unicode.Scalar? {
            let target = index + offset
            return target < scalars.count ? scalars[target] : nil
        }

        private mutating func advanceNewline() {
            if scalars[index] == "\r" {
                index += 1
                if index < scalars.count && scalars[index] == "\n" {
                    index += 1
                }
            } else {
                index += 1
            }
            line += 1
        }

        private mutating func skipLineComment() {
            index += 2
            while index < scalars.count && scalars[index] != "\n" && scalars[index] != "\r" {
                index += 1
            }
        }

        private mutating func skipBlockComment() {
            index += 2
            var depth = 1
            while index < scalars.count && depth > 0 {
                if scalars[index] == "/" && peek(1) == "*" {
                    depth += 1
                    index += 2
                } else if scalars[index] == "*" && peek(1) == "/" {
                    depth -= 1
                    index += 2
                } else if scalars[index] == "\n" || scalars[index] == "\r" {
                    advanceNewline()
                } else {
                    index += 1
                }
            }
        }

        private func hasPounds(_ count: Int, at offset: Int) -> Bool {
            guard count > 0 else { return true }
            for step in 0..<count {
                if peek(offset + step) != "#" { return false }
            }
            return true
        }

        private mutating func scanStringLiteral(pounds: Int) -> Token {
            let startLine = line
            let isMultiline = peek(0) == "\"" && peek(1) == "\"" && peek(2) == "\""
            if isMultiline {
                index += 3
                return scanMultilineString(pounds: pounds, startLine: startLine)
            }
            index += 1
            return scanSingleLineString(pounds: pounds, startLine: startLine)
        }

        private mutating func scanSingleLineString(pounds: Int, startLine: Int) -> Token {
            var value = ""
            var hasInterpolation = false

            while index < scalars.count {
                let scalar = scalars[index]
                if scalar == "\"" && hasPounds(pounds, at: 1) {
                    index += 1 + pounds
                    break
                }
                if scalar == "\n" || scalar == "\r" {
                    break
                }
                if scalar == "\\" && hasPounds(pounds, at: 1) {
                    index += 1 + pounds
                    guard index < scalars.count else { break }
                    if scalars[index] == "(" {
                        hasInterpolation = true
                        skipInterpolationExpression()
                    } else if let decoded = decodeEscape() {
                        value.unicodeScalars.append(decoded)
                    }
                    continue
                }
                value.unicodeScalars.append(scalar)
                index += 1
            }

            return .stringLiteral(value: value, hasInterpolation: hasInterpolation, line: startLine)
        }

        private struct MultilineSegment {
            var leadingWhitespace: String = ""
            var content: String = ""
            var sawContent: Bool = false
            var continued: Bool = false
        }

        private mutating func scanMultilineString(pounds: Int, startLine: Int) -> Token {
            // Skip horizontal whitespace and the opening newline after `"""`.
            while index < scalars.count && (scalars[index] == " " || scalars[index] == "\t") {
                index += 1
            }
            if index < scalars.count && (scalars[index] == "\n" || scalars[index] == "\r") {
                advanceNewline()
            }

            var segments: [MultilineSegment] = [MultilineSegment()]
            var hasInterpolation = false
            var closingIndent = ""

            while index < scalars.count {
                let scalar = scalars[index]

                // Closing delimiter `"""` + pounds `#`.
                if scalar == "\"" && peek(1) == "\"" && peek(2) == "\"" && hasPounds(pounds, at: 3) {
                    if let last = segments.last, !last.sawContent {
                        closingIndent = last.leadingWhitespace
                        segments.removeLast()
                    }
                    index += 3 + pounds
                    break
                }

                if scalar == "\n" || scalar == "\r" {
                    advanceNewline()
                    segments.append(MultilineSegment())
                    continue
                }

                if scalar == "\\" && hasPounds(pounds, at: 1) {
                    let afterBackslash = 1 + pounds
                    // Check for line-continuation escape (`\` + optional horizontal whitespace + newline).
                    var lookahead = afterBackslash
                    while let next = peek(lookahead), next == " " || next == "\t" {
                        lookahead += 1
                    }
                    if let next = peek(lookahead), next == "\n" || next == "\r" {
                        index += lookahead
                        advanceNewline()
                        segments[segments.count - 1].continued = true
                        segments.append(MultilineSegment())
                        continue
                    }

                    index += afterBackslash
                    guard index < scalars.count else { break }
                    if scalars[index] == "(" {
                        hasInterpolation = true
                        segments[segments.count - 1].sawContent = true
                        skipInterpolationExpression()
                    } else if let decoded = decodeEscape() {
                        segments[segments.count - 1].sawContent = true
                        segments[segments.count - 1].content.unicodeScalars.append(decoded)
                    }
                    continue
                }

                if !segments[segments.count - 1].sawContent && (scalar == " " || scalar == "\t") {
                    segments[segments.count - 1].leadingWhitespace.unicodeScalars.append(scalar)
                } else {
                    segments[segments.count - 1].sawContent = true
                    segments[segments.count - 1].content.unicodeScalars.append(scalar)
                }
                index += 1
            }

            var output = ""
            for (offset, segment) in segments.enumerated() {
                if segment.sawContent {
                    if !closingIndent.isEmpty && segment.leadingWhitespace.hasPrefix(closingIndent) {
                        output.append(contentsOf: segment.leadingWhitespace.dropFirst(closingIndent.count))
                    } else {
                        output.append(segment.leadingWhitespace)
                    }
                    output.append(segment.content)
                }
                if offset + 1 < segments.count && !segment.continued {
                    output.append("\n")
                }
            }

            return .stringLiteral(value: output, hasInterpolation: hasInterpolation, line: startLine)
        }

        private mutating func decodeEscape() -> Unicode.Scalar? {
            let escaped = scalars[index]
            index += 1
            switch escaped {
            case "\"": return "\""
            case "'": return "'"
            case "\\": return "\\"
            case "n": return "\n"
            case "r": return "\r"
            case "t": return "\t"
            case "0": return "\0"
            case "u":
                guard index < scalars.count, scalars[index] == "{" else { return "u" }
                index += 1
                var hex = ""
                while index < scalars.count && scalars[index] != "}" {
                    hex.unicodeScalars.append(scalars[index])
                    index += 1
                }
                if index < scalars.count && scalars[index] == "}" {
                    index += 1
                }
                return UInt32(hex, radix: 16).flatMap(Unicode.Scalar.init)
            default:
                return escaped
            }
        }

        private mutating func skipInterpolationExpression() {
            // Current scalar is `(`.
            index += 1
            var depth = 1
            while index < scalars.count && depth > 0 {
                let scalar = scalars[index]
                if scalar == "\n" || scalar == "\r" {
                    advanceNewline()
                } else if scalar == "/" && peek(1) == "/" {
                    skipLineComment()
                } else if scalar == "/" && peek(1) == "*" {
                    skipBlockComment()
                } else if scalar == "\"" {
                    _ = scanStringLiteral(pounds: 0)
                } else if scalar == "#" {
                    var pounds = 0
                    while peek(pounds) == "#" {
                        pounds += 1
                    }
                    if peek(pounds) == "\"" {
                        index += pounds
                        _ = scanStringLiteral(pounds: pounds)
                    } else {
                        index += 1
                    }
                } else if scalar == "(" {
                    depth += 1
                    index += 1
                } else if scalar == ")" {
                    depth -= 1
                    index += 1
                } else {
                    index += 1
                }
            }
        }

        private func isIdentifierStart(_ scalar: Unicode.Scalar) -> Bool {
            let value = scalar.value
            return (value >= 0x41 && value <= 0x5A)
                || (value >= 0x61 && value <= 0x7A)
                || value == 0x5F
                || value >= 0x80
        }

        private func isIdentifierContinue(_ scalar: Unicode.Scalar) -> Bool {
            let value = scalar.value
            return isIdentifierStart(scalar) || (value >= 0x30 && value <= 0x39)
        }
    }
}
