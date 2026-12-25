import Foundation
import SwiftParser
import SwiftSyntax

/// Pure source rewriter: places every planned mutant behind a single per-module integer switch
/// without shifting line numbers, preserving original evaluation order, short-circuiting,
/// `try`, `await`, `inout`, implicit returns and result builders while the switch is off.
public enum MutantRewriter {
    public static let switchIdentifier = "__fugueMutant"

    public static let switchFileContent = """
        import Foundation

        internal let __fugueMutant: Swift.Int = {
            guard let raw = ProcessInfo.processInfo.environment["FUGUE_MUTANT"],
                !raw.isEmpty,
                let value = Swift.Int(raw)
            else {
                return 0
            }
            return value
        }()

        """

    private struct ActiveSite {
        let number: Int
        let action: RewriteAction
    }

    public static func rewrite(
        source: String,
        path: String,
        plan: [PlannedMutant]
    ) -> String {
        let sites = MutantFinder.findSites(in: source, path: path)
        return rewrite(source: source, sites: sites, plan: plan)
    }

    /// Returns the mutant IDs whose switch cannot be emitted without shifting line numbers
    /// (for example an operator operand containing a multi-line string literal).
    public static func unrewritableIDs(in source: String, sites: [MutantSite]) -> Set<String> {
        let bytes = Array(source.utf8)
        let renderer = Renderer(bytes: bytes)
        var excluded: Set<String> = []
        for site in sites where !renderer.canRewrite(site.action) {
            excluded.insert(site.mutant.id)
        }
        return excluded
    }

    public static func rewrite(
        source: String,
        sites: [MutantSite],
        plan: [PlannedMutant]
    ) -> String {
        var numberByID: [String: Int] = [:]
        for mutant in plan where mutant.compiles != false {
            numberByID[mutant.id] = mutant.number
        }
        let bytes = Array(source.utf8)
        let renderer = Renderer(bytes: bytes)
        let active: [ActiveSite] = sites.compactMap { site in
            guard let number = numberByID[site.mutant.id] else { return nil }
            guard renderer.canRewrite(site.action) else { return nil }
            return ActiveSite(number: number, action: site.action)
        }.sorted { lhs, rhs in
            if lhs.action.spanStart != rhs.action.spanStart {
                return lhs.action.spanStart < rhs.action.spanStart
            }
            if lhs.action.spanEnd != rhs.action.spanEnd {
                return lhs.action.spanEnd > rhs.action.spanEnd
            }
            return lhs.number < rhs.number
        }
        guard !active.isEmpty else { return source }
        return renderer.render(range: 0..<bytes.count, sites: active)
    }

    /// Removes `.treatAllWarnings(...)` settings from a `Package.swift` manifest so mutant
    /// switches that trigger compiler warnings (for example unused variables) still compile.
    public static func removeTreatAllWarnings(from packageManifest: String) -> String {
        var result = ""
        let chars = Array(packageManifest)
        var i = 0
        let needle = Array(".treatAllWarnings(")
        while i < chars.count {
            if i + needle.count <= chars.count && Array(chars[i..<(i + needle.count)]) == needle {
                var depth = 1
                var j = i + needle.count
                while j < chars.count && depth > 0 {
                    if chars[j] == "(" {
                        depth += 1
                    } else if chars[j] == ")" {
                        depth -= 1
                    }
                    j += 1
                }
                while j < chars.count && (chars[j] == " " || chars[j] == "\t") {
                    j += 1
                }
                if j < chars.count && chars[j] == "," {
                    j += 1
                }
                if j < chars.count && chars[j] == "\n" {
                    // Trim trailing spaces on the line before `.treatAllWarnings(` when it stood alone.
                    while let last = result.last, last == " " || last == "\t" {
                        result.removeLast()
                    }
                    if result.isEmpty || result.last == "\n" {
                        j += 1
                    }
                }
                i = j
            } else {
                result.append(chars[i])
                i += 1
            }
        }
        return result
    }

    /// Strips every mutant switch emitted by `MutantRewriter` back to its switch-off original form.
    /// Used both to recover switch-independent function text for cache keys and to verify equivalence.
    public static func stripSwitches(from source: String) -> String {
        var current = stripEarlyReturns(from: source)
        // Iteratively peel outer switch wrappers (skip `if` and ternary expressions) until none remain.
        for _ in 0..<256 {
            let next = stripOnePass(from: current)
            if next == current {
                break
            }
            current = next
        }
        return current
    }

    private static func stripEarlyReturns(from source: String) -> String {
        let prefix = " if \(switchIdentifier) == "
        var result = ""
        var cursor = source.startIndex
        while let matchRange = source.range(of: prefix, range: cursor..<source.endIndex) {
            result += source[cursor..<matchRange.lowerBound]
            var scan = matchRange.upperBound
            while scan < source.endIndex && source[scan].isNumber {
                scan = source.index(after: scan)
            }
            let afterDigits = source[scan...]
            if afterDigits.hasPrefix(" { return"),
                let endRange = source.range(of: " };", range: scan..<source.endIndex)
            {
                cursor = endRange.upperBound
            } else {
                result += source[matchRange]
                cursor = matchRange.upperBound
            }
        }
        result += source[cursor...]
        return result
    }

    private static func stripOnePass(from source: String) -> String {
        let tree = Parser.parse(source: source)
        let finder = SwitchStripFinder(viewMode: .sourceAccurate)
        finder.walk(tree)
        guard !finder.replacements.isEmpty else { return source }

        let bytes = Array(source.utf8)
        let sorted = finder.replacements.sorted { $0.start < $1.start }
        var output = ""
        var cursor = 0
        for item in sorted {
            guard item.start >= cursor else { continue }
            if item.start > cursor {
                output += String(decoding: bytes[cursor..<item.start], as: UTF8.self)
            }
            output += String(decoding: bytes[item.innerStart..<item.innerEnd], as: UTF8.self)
            cursor = item.end
        }
        if cursor < bytes.count {
            output += String(decoding: bytes[cursor..<bytes.count], as: UTF8.self)
        }
        return output
    }

    private struct Renderer {
        let bytes: [UInt8]

        func slice(_ range: Range<Int>) -> String {
            guard range.lowerBound <= range.upperBound,
                range.lowerBound >= 0,
                range.upperBound <= bytes.count
            else {
                return ""
            }
            return String(decoding: bytes[range], as: UTF8.self)
        }

        func render(range: Range<Int>, sites: [ActiveSite]) -> String {
            var output = ""
            var cursor = range.lowerBound
            var index = 0
            while index < sites.count {
                let site = sites[index]
                let spanStart = site.action.spanStart
                let spanEnd = site.action.spanEnd
                if spanStart > cursor {
                    output += slice(cursor..<spanStart)
                }
                var nested: [ActiveSite] = []
                var nextIndex = index + 1
                if spanStart < spanEnd {
                    while nextIndex < sites.count && sites[nextIndex].action.spanEnd <= spanEnd {
                        nested.append(sites[nextIndex])
                        nextIndex += 1
                    }
                }
                output += renderSite(site, nested: nested)
                cursor = spanEnd
                index = nextIndex
            }
            if cursor < range.upperBound {
                output += slice(cursor..<range.upperBound)
            }
            return output
        }

        func canRewrite(_ action: RewriteAction) -> Bool {
            switch action {
            case .earlyReturn, .skipStatement, .booleanLiteral:
                return true
            case .binaryOperator(_, _, let lhsStart, let lhsEnd, _, _, let rhsStart, let rhsEnd, _):
                return singleLineRaw(lhsStart..<lhsEnd) != nil && singleLineRaw(rhsStart..<rhsEnd) != nil
            case .dropOne(_, _, let lhsStart, let lhsEnd):
                return singleLineRaw(lhsStart..<lhsEnd) != nil
            }
        }

        private func renderSite(_ site: ActiveSite, nested: [ActiveSite]) -> String {
            switch site.action {
            case .earlyReturn(_, let returnExpression):
                if let returnExpression {
                    return " if \(MutantRewriter.switchIdentifier) == \(site.number) { return \(returnExpression) };"
                }
                return " if \(MutantRewriter.switchIdentifier) == \(site.number) { return };"

            case .skipStatement(let start, let end):
                let inner = render(range: start..<end, sites: nested)
                return "if \(MutantRewriter.switchIdentifier) != \(site.number) { \(inner) }"

            case .booleanLiteral(_, _, let flippedValue):
                let mutated = flippedValue ? "true" : "false"
                let original = flippedValue ? "false" : "true"
                return "(\(MutantRewriter.switchIdentifier) == \(site.number) ? \(mutated) : \(original))"

            case .binaryOperator(
                let start, let end,
                let lhsStart, let lhsEnd,
                let opStart, let opEnd,
                let rhsStart, let rhsEnd,
                let mutatedOperator
            ):
                guard let rawLHS = singleLineRaw(lhsStart..<lhsEnd),
                    let rawRHS = singleLineRaw(rhsStart..<rhsEnd)
                else {
                    return render(range: start..<end, sites: nested)
                }
                let lhsNested = nested.filter { $0.action.spanStart >= lhsStart && $0.action.spanEnd <= lhsEnd }
                let rhsNested = nested.filter { $0.action.spanStart >= rhsStart && $0.action.spanEnd <= rhsEnd }
                let switchedLHS = render(range: lhsStart..<lhsEnd, sites: lhsNested)
                let switchedRHS = render(range: rhsStart..<rhsEnd, sites: rhsNested)
                let gap1 = slice(lhsEnd..<opStart)
                let opText = slice(opStart..<opEnd)
                let gap2 = slice(opEnd..<rhsStart)
                return "(\(MutantRewriter.switchIdentifier) == \(site.number) ? ((\(rawLHS)) \(mutatedOperator) (\(rawRHS))) : (\(switchedLHS)\(gap1)\(opText)\(gap2)\(switchedRHS)))"

            case .dropOne(let start, let end, let lhsStart, let lhsEnd):
                guard let rawLHS = singleLineRaw(lhsStart..<lhsEnd) else {
                    return render(range: start..<end, sites: nested)
                }
                let lhsNested = nested.filter { $0.action.spanStart >= lhsStart && $0.action.spanEnd <= lhsEnd }
                let switchedLHS = render(range: lhsStart..<lhsEnd, sites: lhsNested)
                let rest = slice(lhsEnd..<end)
                return "(\(MutantRewriter.switchIdentifier) == \(site.number) ? (\(rawLHS)) : (\(switchedLHS)\(rest)))"
            }
        }

        /// Flattens an expression slice onto one line without comments so the active branch of a
        /// ternary switch never shifts line numbers in the file. Returns `nil` when the slice
        /// cannot be flattened onto one line (for example when it contains a multi-line string literal).
        private func singleLineRaw(_ range: Range<Int>) -> String? {
            let raw = slice(range)
            if !raw.contains("\n") && !raw.contains("\r") && !raw.contains("//") && !raw.contains("/*") {
                return raw
            }
            let tree = Parser.parse(source: raw)
            let tokens = Array(tree.tokens(viewMode: .sourceAccurate))
            if tokens.contains(where: { $0.tokenKind == .multilineStringQuote }) {
                return nil
            }
            var result = ""
            for (idx, token) in tokens.enumerated() {
                if idx > 0 {
                    let prev = tokens[idx - 1]
                    let needsSemi = Self.endsNonFinalCodeBlockItem(prev) && prev.text != ";"
                    if needsSemi {
                        result += "; "
                    } else if !prev.trailingTrivia.isEmpty || !token.leadingTrivia.isEmpty {
                        if token.tokenKind != .period {
                            result += " "
                        }
                    }
                }
                result += token.text
            }
            if result.contains("\n") || result.contains("\r") {
                return nil
            }
            return result
        }

        private static func endsNonFinalCodeBlockItem(_ token: TokenSyntax) -> Bool {
            var current: Syntax? = Syntax(token)
            while let node = current {
                if let item = node.as(CodeBlockItemSyntax.self),
                    let list = item.parent?.as(CodeBlockItemListSyntax.self),
                    list.count > 1,
                    let lastToken = item.lastToken(viewMode: .sourceAccurate),
                    lastToken.id == token.id,
                    let lastItem = list.last,
                    lastItem.id != item.id
                {
                    return true
                }
                current = node.parent
            }
            return false
        }
    }
}

private struct StripReplacement {
    let start: Int
    let end: Int
    let innerStart: Int
    let innerEnd: Int
}

private final class SwitchStripFinder: SyntaxVisitor {
    var replacements: [StripReplacement] = []

    override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind {
        guard node.elseBody == nil,
            node.conditions.count == 1,
            let first = node.conditions.first,
            case .expression(let condExpr) = first.condition,
            isSwitchCheck(condExpr, operatorText: "!=")
        else {
            return .visitChildren
        }
        guard let firstStmt = node.body.statements.first,
            let lastStmt = node.body.statements.last
        else {
            return .visitChildren
        }
        replacements.append(
            StripReplacement(
                start: node.positionAfterSkippingLeadingTrivia.utf8Offset,
                end: node.endPositionBeforeTrailingTrivia.utf8Offset,
                innerStart: firstStmt.positionAfterSkippingLeadingTrivia.utf8Offset,
                innerEnd: lastStmt.endPositionBeforeTrailingTrivia.utf8Offset
            )
        )
        return .skipChildren
    }

    override func visit(_ node: TupleExprSyntax) -> SyntaxVisitorContinueKind {
        guard node.elements.count == 1,
            let element = node.elements.first,
            element.label == nil,
            let seq = element.expression.as(SequenceExprSyntax.self)
        else {
            return .visitChildren
        }
        let items = Array(seq.elements)
        guard items.count >= 5,
            let ref = items[0].as(DeclReferenceExprSyntax.self),
            ref.baseName.text == MutantRewriter.switchIdentifier,
            let eqOp = items[1].as(BinaryOperatorExprSyntax.self),
            eqOp.operator.text == "==",
            items[2].is(IntegerLiteralExprSyntax.self),
            items[3].is(UnresolvedTernaryExprSyntax.self)
        else {
            return .visitChildren
        }
        let falseStart: Int
        let falseEnd: Int
        if items.count == 5,
            let wrapped = items[4].as(TupleExprSyntax.self),
            wrapped.elements.count == 1,
            let only = wrapped.elements.first,
            only.label == nil
        {
            falseStart = only.expression.positionAfterSkippingLeadingTrivia.utf8Offset
            falseEnd = only.expression.endPositionBeforeTrailingTrivia.utf8Offset
        } else {
            falseStart = items[4].positionAfterSkippingLeadingTrivia.utf8Offset
            falseEnd = items[items.count - 1].endPositionBeforeTrailingTrivia.utf8Offset
        }
        replacements.append(
            StripReplacement(
                start: node.positionAfterSkippingLeadingTrivia.utf8Offset,
                end: node.endPositionBeforeTrailingTrivia.utf8Offset,
                innerStart: falseStart,
                innerEnd: falseEnd
            )
        )
        return .skipChildren
    }

    private func isSwitchCheck(_ expr: ExprSyntax, operatorText: String) -> Bool {
        guard let seq = expr.as(SequenceExprSyntax.self) else { return false }
        let items = Array(seq.elements)
        guard items.count == 3,
            let ref = items[0].as(DeclReferenceExprSyntax.self),
            ref.baseName.text == MutantRewriter.switchIdentifier,
            let op = items[1].as(BinaryOperatorExprSyntax.self),
            op.operator.text == operatorText,
            items[2].is(IntegerLiteralExprSyntax.self)
        else {
            return false
        }
        return true
    }
}
