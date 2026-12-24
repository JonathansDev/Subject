import Foundation
import SwiftParser
import SwiftSyntax

/// Pure AST finder: takes Swift source text and a repo-relative path, returns every mutant site
/// ordered by line and column with stable IDs and rewrite actions.
public enum MutantFinder {
    public static func findSites(in source: String, path: String) -> [MutantSite] {
        guard !isInPlatformFolder(path) else { return [] }
        let sourceFile = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: path, tree: sourceFile)
        let visitor = FinderVisitor(path: path, converter: converter)
        visitor.walk(sourceFile)
        return visitor.buildSites()
    }

    public static func findMutants(in source: String, path: String, startingNumber: Int = 1) -> [PlannedMutant] {
        let sites = findSites(in: source, path: path)
        return sites.enumerated().map { index, site in
            site.mutant.withNumber(startingNumber + index)
        }
    }

    public static func isInPlatformFolder(_ path: String) -> Bool {
        path.split(separator: "/").contains("Platform")
    }

    public static func strippedStatement(_ node: some SyntaxProtocol) -> String {
        node.tokens(viewMode: .sourceAccurate).map(\.text).joined()
    }

    public static func earlyReturnValue(for returnClause: ReturnClauseSyntax?) -> (original: String, expression: String?)? {
        guard let returnClause else {
            return (original: "Void", expression: nil)
        }
        return earlyReturnValue(forType: returnClause.type)
    }

    public static func earlyReturnValue(forType type: TypeSyntax) -> (original: String, expression: String?)? {
        let original = type.trimmedDescription
        guard let expression = defaultReturnExpression(for: type) else {
            return nil
        }
        return (original: original, expression: expression.isEmpty ? nil : expression)
    }

    /// Returns `""` for `Void` (meaning bare `return`), a Swift literal for supported types,
    /// or `nil` when the type is not eligible for an early `return` mutant.
    private static func defaultReturnExpression(for rawType: TypeSyntax) -> String? {
        if rawType.is(SomeOrAnyTypeSyntax.self) {
            return nil
        }
        if let attributed = rawType.as(AttributedTypeSyntax.self) {
            return defaultReturnExpression(for: attributed.baseType)
        }
        if rawType.is(OptionalTypeSyntax.self) || rawType.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
            return "nil"
        }
        if rawType.is(ArrayTypeSyntax.self) {
            return "[]"
        }
        if rawType.is(DictionaryTypeSyntax.self) {
            return "[:]"
        }
        if let tuple = rawType.as(TupleTypeSyntax.self) {
            if tuple.elements.isEmpty {
                return ""
            }
            return nil
        }
        if let identifier = rawType.as(IdentifierTypeSyntax.self) {
            return defaultReturnExpression(forTypeName: identifier.name.text)
        }
        if let member = rawType.as(MemberTypeSyntax.self),
            let base = member.baseType.as(IdentifierTypeSyntax.self),
            base.name.text == "Swift"
        {
            return defaultReturnExpression(forTypeName: member.name.text)
        }
        return nil
    }

    private static let numberTypes: Set<String> = [
        "Int", "Int8", "Int16", "Int32", "Int64", "Int128",
        "UInt", "UInt8", "UInt16", "UInt32", "UInt64", "UInt128",
        "Float", "Float16", "Float32", "Float64", "Double", "CGFloat", "TimeInterval",
    ]

    private static func defaultReturnExpression(forTypeName name: String) -> String? {
        switch name {
        case "Void":
            return ""
        case "Bool":
            return "false"
        case "String":
            return "\"\""
        case "Optional":
            return "nil"
        case "Array", "Set", "ContiguousArray", "ArraySlice":
            return "[]"
        case "Dictionary":
            return "[:]"
        default:
            if numberTypes.contains(name) {
                return "0"
            }
            return nil
        }
    }

    /// Extracts enclosing callable text (stripped of leading/trailing trivia) keyed by function name,
    /// for computing cache keys in `run`.
    public static func enclosingFunctionTexts(in source: String, path: String) -> [String: String] {
        let sourceFile = Parser.parse(source: source)
        let collector = FunctionTextCollector(viewMode: .sourceAccurate)
        collector.walk(sourceFile)
        var texts = collector.texts
        texts["file"] = source
        return texts
    }

    /// Returns line and UTF-8 spans of every function, initializer, accessor and closure-valued
    /// property in `source` so `MutantBuilder` can map off-line errors to their innermost scope.
    public static func findScopes(in source: String, path: String) -> [SourceScope] {
        guard !isInPlatformFolder(path) else { return [] }
        let sourceFile = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: path, tree: sourceFile)
        let collector = ScopeCollector(path: path, converter: converter)
        collector.walk(sourceFile)
        return collector.scopes
    }
}

public struct SourceScope: Sendable, Equatable, Hashable {
    public let path: String
    public let startLine: Int
    public let endLine: Int
    public let utf8Start: Int
    public let utf8End: Int

    public init(path: String, startLine: Int, endLine: Int, utf8Start: Int, utf8End: Int) {
        self.path = path
        self.startLine = startLine
        self.endLine = endLine
        self.utf8Start = utf8Start
        self.utf8End = utf8End
    }

    public func contains(line: Int) -> Bool {
        line >= startLine && line <= endLine
    }

    public func contains(_ site: MutantSite) -> Bool {
        site.mutant.path == path
            && site.action.spanStart >= utf8Start
            && site.action.spanEnd <= utf8End
    }
}

private enum ScopeEntry {
    case type(String)
    case callable(name: String, isResultBuilder: Bool)

    var name: String {
        switch self {
        case .type(let value): value
        case .callable(let value, _): value
        }
    }

    var isCallable: Bool {
        if case .callable = self { return true }
        return false
    }

    var isResultBuilder: Bool {
        if case .callable(_, let flag) = self { return flag }
        return false
    }
}

private struct AccessorContext {
    let ownerName: String
    let returnType: TypeSyntax?
    let headerStripped: String
    let isResultBuilder: Bool
}

private struct RawSite {
    let line: Int
    let column: Int
    let startLine: Int
    let endLine: Int
    let utf8Start: Int
    let function: String
    let kind: MutantKind
    let original: String
    let strippedStatement: String
    let action: RewriteAction
}

private final class FinderVisitor: SyntaxVisitor {
    private static let comparisonFlips: [String: String] = [
        "==": "!=",
        "!=": "==",
        "<": ">=",
        ">=": "<",
        ">": "<=",
        "<=": ">",
    ]

    private static let logicFlips: [String: String] = [
        "&&": "||",
        "||": "&&",
    ]

    private static let oneOperators: Set<String> = ["+", "-", "&+", "&-"]

    private static let excludedCalls: Set<String> = [
        "precondition",
        "preconditionFailure",
        "assert",
        "assertionFailure",
        "fatalError",
    ]

    private let path: String
    private let converter: SourceLocationConverter
    private var scopeStack: [ScopeEntry] = []
    private var statementStack: [Syntax] = []
    private var accessorContextStack: [AccessorContext] = []
    private var pushedImplicitGetterOnBinding: [Bool] = []
    private var pushedImplicitGetterOnSubscript: [Bool] = []
    private var rawSites: [RawSite] = []

    init(path: String, converter: SourceLocationConverter) {
        self.path = path
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    func buildSites() -> [MutantSite] {
        let sorted = rawSites.sorted { lhs, rhs in
            if lhs.line != rhs.line { return lhs.line < rhs.line }
            if lhs.column != rhs.column { return lhs.column < rhs.column }
            if lhs.utf8Start != rhs.utf8Start { return lhs.utf8Start < rhs.utf8Start }
            return lhs.kind.sortOrder < rhs.kind.sortOrder
        }

        var occurrenceCounts: [String: Int] = [:]
        var result: [MutantSite] = []
        result.reserveCapacity(sorted.count)

        for (index, item) in sorted.enumerated() {
            let countKey = "\(item.function)\n\(item.kind.rawValue)\n\(item.original)"
            let occurrence = occurrenceCounts[countKey, default: 0] + 1
            occurrenceCounts[countKey] = occurrence

            let id = Hashing.mutantID(
                path: path,
                function: item.function,
                kind: item.kind,
                original: item.original,
                occurrence: occurrence,
                strippedStatement: item.strippedStatement
            )
            let fingerprint = Hashing.sha256Prefix12(item.strippedStatement)
            let planned = PlannedMutant(
                number: index + 1,
                id: id,
                path: path,
                line: item.line,
                column: item.column,
                function: item.function,
                kind: item.kind,
                original: item.original,
                statement: fingerprint
            )
            result.append(
                MutantSite(
                    mutant: planned,
                    action: item.action,
                    startLine: item.startLine,
                    endLine: item.endLine
                )
            )
        }
        return result
    }

    // MARK: - Helpers

    private var enclosingFunction: String {
        guard scopeStack.contains(where: \.isCallable) else {
            return "file"
        }
        return scopeStack.map(\.name).joined(separator: ".")
    }

    private var isInsideResultBuilder: Bool {
        scopeStack.contains(where: \.isResultBuilder)
    }

    private var currentStrippedStatement: String {
        if let stmt = statementStack.last {
            return MutantFinder.strippedStatement(stmt)
        }
        return ""
    }

    private static func hasResultBuilderAttribute(_ attributes: AttributeListSyntax) -> Bool {
        for element in attributes {
            if case .attribute(let attr) = element {
                let name = attr.attributeName.trimmedDescription
                if name.hasSuffix("Builder") {
                    return true
                }
            }
        }
        return false
    }

    private static func parameterLabels(_ clause: FunctionParameterClauseSyntax) -> String {
        clause.parameters.map { "\($0.firstName.text):" }.joined()
    }

    private static func nonIfConfigStatementCount(in statements: CodeBlockItemListSyntax) -> Int {
        statements.reduce(into: 0) { count, item in
            if case .decl(let decl) = item.item, decl.is(IfConfigDeclSyntax.self) {
                return
            }
            count += 1
        }
    }

    private static func headerTokensStripped(of node: some SyntaxProtocol, before limit: AbsolutePosition) -> String {
        node.tokens(viewMode: .sourceAccurate)
            .filter { $0.positionAfterSkippingLeadingTrivia < limit }
            .map(\.text)
            .joined()
    }

    private static func isExcludedCall(_ call: FunctionCallExprSyntax) -> Bool {
        if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self) {
            return excludedCalls.contains(ref.baseName.text)
        }
        if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
            let base = member.base?.as(DeclReferenceExprSyntax.self),
            base.baseName.text == "Swift"
        {
            return excludedCalls.contains(member.declName.baseName.text)
        }
        return false
    }

    private static func calledName(of call: FunctionCallExprSyntax) -> String {
        var callee = call.calledExpression
        while true {
            if let specialized = callee.as(GenericSpecializationExprSyntax.self) {
                callee = specialized.expression
            } else if let optional = callee.as(OptionalChainingExprSyntax.self) {
                callee = optional.expression
            } else {
                break
            }
        }
        if let ref = callee.as(DeclReferenceExprSyntax.self) {
            return ref.baseName.text
        }
        if let member = callee.as(MemberAccessExprSyntax.self) {
            return member.declName.baseName.text
        }
        return callee.trimmedDescription
    }

    private static func unwrapEffects(_ expr: ExprSyntax) -> ExprSyntax {
        var current = expr
        while true {
            if let tryExpr = current.as(TryExprSyntax.self) {
                current = tryExpr.expression
            } else if let awaitExpr = current.as(AwaitExprSyntax.self) {
                current = awaitExpr.expression
            } else {
                return current
            }
        }
    }

    private static func isVoidType(_ type: TypeSyntax?) -> Bool {
        guard let type else { return true }
        if let tuple = type.as(TupleTypeSyntax.self) {
            return tuple.elements.isEmpty
        }
        if let id = type.as(IdentifierTypeSyntax.self) {
            return id.name.text == "Void"
        }
        if let member = type.as(MemberTypeSyntax.self),
            let base = member.baseType.as(IdentifierTypeSyntax.self),
            base.name.text == "Swift"
        {
            return member.name.text == "Void"
        }
        return false
    }

    /// Returns true when a single-expression statement is an implicit return whose removal
    /// would break value-returning semantics or type inference.
    private func isImplicitReturnItem(_ item: CodeBlockItemSyntax, isAssignment: Bool) -> Bool {
        guard let list = item.parent?.as(CodeBlockItemListSyntax.self), list.count == 1 else {
            return false
        }
        guard let listParent = list.parent else { return false }

        if let closure = listParent.as(ClosureExprSyntax.self) {
            if isAssignment { return false }
            if let returnClause = closure.signature?.returnClause {
                return !Self.isVoidType(returnClause.type)
            }
            return true
        }

        if let accessorBlock = listParent.as(AccessorBlockSyntax.self) {
            if let binding = accessorBlock.parent?.as(PatternBindingSyntax.self) {
                return !Self.isVoidType(binding.typeAnnotation?.type)
            }
            if let subscriptDecl = accessorBlock.parent?.as(SubscriptDeclSyntax.self) {
                return !Self.isVoidType(subscriptDecl.returnClause.type)
            }
        }

        if let codeBlock = listParent.as(CodeBlockSyntax.self), let blockParent = codeBlock.parent {
            if let funcDecl = blockParent.as(FunctionDeclSyntax.self) {
                return !Self.isVoidType(funcDecl.signature.returnClause?.type)
            }
            if let accessor = blockParent.as(AccessorDeclSyntax.self),
                accessor.accessorSpecifier.tokenKind == .keyword(.get)
            {
                return !Self.isVoidType(accessorContextStack.last?.returnType)
            }
            if let ifExpr = blockParent.as(IfExprSyntax.self) {
                return isExpressionPosition(Syntax(ifExpr))
            }
        }

        if let switchCase = listParent.as(SwitchCaseSyntax.self),
            let caseList = switchCase.parent,
            let switchExpr = caseList.parent?.as(SwitchExprSyntax.self)
        {
            return isExpressionPosition(Syntax(switchExpr))
        }

        return false
    }

    private static func hasCompleteElseChain(_ ifExpr: IfExprSyntax) -> Bool {
        var current = ifExpr
        while true {
            guard let elseBody = current.elseBody else { return false }
            switch elseBody {
            case .codeBlock:
                return true
            case .ifExpr(let next):
                current = next
            }
        }
    }

    private func isExpressionPosition(_ node: Syntax) -> Bool {
        var current = node
        var outermostIf = node.as(IfExprSyntax.self)
        while let parent = current.parent {
            if let parentIf = parent.as(IfExprSyntax.self) {
                current = parent
                outermostIf = parentIf
                continue
            }
            if parent.is(ExpressionStmtSyntax.self) {
                if let outerIf = outermostIf, !Self.hasCompleteElseChain(outerIf) {
                    return false
                }
                current = parent
                continue
            }
            if parent.is(LabeledStmtSyntax.self) {
                return false
            }
            if let item = parent.as(CodeBlockItemSyntax.self) {
                if let outerIf = outermostIf, !Self.hasCompleteElseChain(outerIf) {
                    return false
                }
                return isImplicitReturnItem(item, isAssignment: false)
            }
            return true
        }
        return false
    }

    private func record(
        at position: AbsolutePosition,
        endPosition: AbsolutePosition,
        kind: MutantKind,
        original: String,
        strippedStatement: String,
        action: RewriteAction
    ) {
        let startLoc = converter.location(for: position)
        let endLoc = converter.location(for: endPosition)
        rawSites.append(
            RawSite(
                line: startLoc.line,
                column: startLoc.column,
                startLine: startLoc.line,
                endLine: max(startLoc.line, endLoc.line),
                utf8Start: position.utf8Offset,
                function: enclosingFunction,
                kind: kind,
                original: original,
                strippedStatement: strippedStatement,
                action: action
            )
        )
    }

    // MARK: - Never Changed Exclusions

    override func visit(_ node: IfConfigDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: DeferStmtSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: DeinitializerDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: FunctionParameterSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: EnumCaseParameterSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: ClosureParameterSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: GenericWhereClauseSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: GenericParameterClauseSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: ExpressionPatternSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: ValueBindingPatternSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: TuplePatternSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: IdentifierPatternSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: WildcardPatternSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: IsTypePatternSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: OptionalPatternSyntax) -> SyntaxVisitorContinueKind { .skipChildren }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if Self.isExcludedCall(node) {
            return .skipChildren
        }
        return .visitChildren
    }

    // MARK: - Type Scopes

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: ProtocolDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(MutantFinder.strippedStatement(node.extendedType)))
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { scopeStack.removeLast() }

    // MARK: - Callables & `return` Mutants

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = "\(node.name.text)(\(Self.parameterLabels(node.signature.parameterClause)))"
        let isBuilder = Self.hasResultBuilderAttribute(node.attributes)
        scopeStack.append(.callable(name: name, isResultBuilder: isBuilder))

        if let body = node.body,
            !isInsideResultBuilder,
            Self.nonIfConfigStatementCount(in: body.statements) > 1,
            let returnInfo = MutantFinder.earlyReturnValue(for: node.signature.returnClause)
        {
            let bracePos = body.leftBrace.positionAfterSkippingLeadingTrivia
            let insertOffset = body.leftBrace.endPositionBeforeTrailingTrivia.utf8Offset
            let header = Self.headerTokensStripped(of: node, before: bracePos)
            record(
                at: bracePos,
                endPosition: bracePos,
                kind: .return,
                original: returnInfo.original,
                strippedStatement: header,
                action: .earlyReturn(insertOffset: insertOffset, returnExpression: returnInfo.expression)
            )
        }
        return .visitChildren
    }

    override func visitPost(_ node: FunctionDeclSyntax) {
        scopeStack.removeLast()
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        let mark = node.optionalMark?.text ?? ""
        let name = "init\(mark)(\(Self.parameterLabels(node.signature.parameterClause)))"
        let isBuilder = Self.hasResultBuilderAttribute(node.attributes)
        scopeStack.append(.callable(name: name, isResultBuilder: isBuilder))
        return .visitChildren
    }

    override func visitPost(_ node: InitializerDeclSyntax) {
        scopeStack.removeLast()
    }

    override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = "subscript(\(Self.parameterLabels(node.parameterClause)))"
        let isBuilder = Self.hasResultBuilderAttribute(node.attributes)
        let returnType = node.returnClause.type
        let header: String
        if let block = node.accessorBlock {
            header = Self.headerTokensStripped(of: node, before: block.leftBrace.positionAfterSkippingLeadingTrivia)
        } else {
            header = MutantFinder.strippedStatement(node)
        }
        accessorContextStack.append(
            AccessorContext(ownerName: name, returnType: returnType, headerStripped: header, isResultBuilder: isBuilder)
        )

        var pushedGetter = false
        if let block = node.accessorBlock, case .getter(let statements) = block.accessors {
            scopeStack.append(.callable(name: "\(name).get", isResultBuilder: isBuilder))
            pushedGetter = true
            if !isInsideResultBuilder,
                Self.nonIfConfigStatementCount(in: statements) > 1,
                let returnInfo = MutantFinder.earlyReturnValue(forType: returnType)
            {
                let bracePos = block.leftBrace.positionAfterSkippingLeadingTrivia
                let insertOffset = block.leftBrace.endPositionBeforeTrailingTrivia.utf8Offset
                record(
                    at: bracePos,
                    endPosition: bracePos,
                    kind: .return,
                    original: returnInfo.original,
                    strippedStatement: header,
                    action: .earlyReturn(insertOffset: insertOffset, returnExpression: returnInfo.expression)
                )
            }
        }
        pushedImplicitGetterOnSubscript.append(pushedGetter)
        return .visitChildren
    }

    override func visitPost(_ node: SubscriptDeclSyntax) {
        if pushedImplicitGetterOnSubscript.removeLast() {
            scopeStack.removeLast()
        }
        accessorContextStack.removeLast()
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        let isLet = node.bindingSpecifier.tokenKind == .keyword(.let)
        let isStatic = node.modifiers.contains { modifier in
            modifier.name.tokenKind == .keyword(.static) || modifier.name.tokenKind == .keyword(.class)
        }
        let isGlobal = scopeStack.isEmpty
        if isLet && (isGlobal || isStatic) {
            return .skipChildren
        }
        return .visitChildren
    }

    override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        let varDecl = node.parent?.parent?.as(VariableDeclSyntax.self)
        let isBuilder = varDecl.map { Self.hasResultBuilderAttribute($0.attributes) } ?? false
        let propName = MutantFinder.strippedStatement(node.pattern)
        let returnType = node.typeAnnotation?.type
        let header: String
        if let block = node.accessorBlock {
            header = Self.headerTokensStripped(of: node, before: block.leftBrace.positionAfterSkippingLeadingTrivia)
        } else {
            header = MutantFinder.strippedStatement(node)
        }

        accessorContextStack.append(
            AccessorContext(ownerName: propName, returnType: returnType, headerStripped: header, isResultBuilder: isBuilder)
        )

        var pushedGetter = false
        if let block = node.accessorBlock, case .getter(let statements) = block.accessors {
            scopeStack.append(.callable(name: "\(propName).get", isResultBuilder: isBuilder))
            pushedGetter = true
            if !isInsideResultBuilder,
                let returnType,
                Self.nonIfConfigStatementCount(in: statements) > 1,
                let returnInfo = MutantFinder.earlyReturnValue(forType: returnType)
            {
                let bracePos = block.leftBrace.positionAfterSkippingLeadingTrivia
                let insertOffset = block.leftBrace.endPositionBeforeTrailingTrivia.utf8Offset
                record(
                    at: bracePos,
                    endPosition: bracePos,
                    kind: .return,
                    original: returnInfo.original,
                    strippedStatement: header,
                    action: .earlyReturn(insertOffset: insertOffset, returnExpression: returnInfo.expression)
                )
            }
        }
        pushedImplicitGetterOnBinding.append(pushedGetter)
        return .visitChildren
    }

    override func visitPost(_ node: PatternBindingSyntax) {
        if pushedImplicitGetterOnBinding.removeLast() {
            scopeStack.removeLast()
        }
        accessorContextStack.removeLast()
    }

    override func visit(_ node: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
        let context = accessorContextStack.last
        let owner = context?.ownerName ?? "accessor"
        let accessorName = node.accessorSpecifier.text
        let isBuilder = (context?.isResultBuilder ?? false) || Self.hasResultBuilderAttribute(node.attributes)
        scopeStack.append(.callable(name: "\(owner).\(accessorName)", isResultBuilder: isBuilder))

        if node.accessorSpecifier.tokenKind == .keyword(.get),
            let body = node.body,
            !isInsideResultBuilder,
            let returnType = context?.returnType,
            Self.nonIfConfigStatementCount(in: body.statements) > 1,
            let returnInfo = MutantFinder.earlyReturnValue(forType: returnType)
        {
            let bracePos = body.leftBrace.positionAfterSkippingLeadingTrivia
            let insertOffset = body.leftBrace.endPositionBeforeTrailingTrivia.utf8Offset
            let header = (context?.headerStripped ?? owner) + "get"
            record(
                at: bracePos,
                endPosition: bracePos,
                kind: .return,
                original: returnInfo.original,
                strippedStatement: header,
                action: .earlyReturn(insertOffset: insertOffset, returnExpression: returnInfo.expression)
            )
        }
        return .visitChildren
    }

    override func visitPost(_ node: AccessorDeclSyntax) {
        scopeStack.removeLast()
    }

    // MARK: - Statements & `skip` Mutants

    override func visit(_ node: MemberBlockItemSyntax) -> SyntaxVisitorContinueKind {
        statementStack.append(Syntax(node))
        return .visitChildren
    }

    override func visitPost(_ node: MemberBlockItemSyntax) {
        statementStack.removeLast()
    }

    override func visit(_ node: CodeBlockItemSyntax) -> SyntaxVisitorContinueKind {
        statementStack.append(Syntax(node))

        if !isInsideResultBuilder, case .expr(let rawExpr) = node.item {
            let unwrapped = Self.unwrapEffects(rawExpr)
            if let opText = SequenceFolder.assignmentOperatorText(in: unwrapped) {
                if !isImplicitReturnItem(node, isAssignment: true) {
                    let startPos = node.positionAfterSkippingLeadingTrivia
                    let endPos = node.endPositionBeforeTrailingTrivia
                    record(
                        at: startPos,
                        endPosition: endPos,
                        kind: .skip,
                        original: opText,
                        strippedStatement: MutantFinder.strippedStatement(node),
                        action: .skipStatement(startOffset: startPos.utf8Offset, endOffset: endPos.utf8Offset)
                    )
                }
            } else if let call = unwrapped.as(FunctionCallExprSyntax.self), !Self.isExcludedCall(call) {
                if !isImplicitReturnItem(node, isAssignment: false) {
                    let startPos = node.positionAfterSkippingLeadingTrivia
                    let endPos = node.endPositionBeforeTrailingTrivia
                    record(
                        at: startPos,
                        endPosition: endPos,
                        kind: .skip,
                        original: Self.calledName(of: call),
                        strippedStatement: MutantFinder.strippedStatement(node),
                        action: .skipStatement(startOffset: startPos.utf8Offset, endOffset: endPos.utf8Offset)
                    )
                }
            }
        }
        return .visitChildren
    }

    override func visitPost(_ node: CodeBlockItemSyntax) {
        statementStack.removeLast()
    }

    // MARK: - Expression Mutants (`comparison`, `logic`, `one`, `boolean`)

    override func visit(_ node: BooleanLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        let token = node.literal
        let isTrue = token.tokenKind == .keyword(.true)
        let original = token.text
        let startPos = node.positionAfterSkippingLeadingTrivia
        let endPos = node.endPositionBeforeTrailingTrivia
        record(
            at: startPos,
            endPosition: endPos,
            kind: .boolean,
            original: original,
            strippedStatement: currentStrippedStatement,
            action: .booleanLiteral(
                startOffset: startPos.utf8Offset,
                endOffset: endPos.utf8Offset,
                flippedValue: !isTrue
            )
        )
        return .skipChildren
    }

    override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        if let folded = SequenceFolder.fold(node) {
            inspectFolded(folded)
        }
        return .visitChildren
    }

    override func visit(_ node: InfixOperatorExprSyntax) -> SyntaxVisitorContinueKind {
        if let binOp = node.operator.as(BinaryOperatorExprSyntax.self) {
            inspectBinary(
                lhsStart: node.leftOperand.positionAfterSkippingLeadingTrivia.utf8Offset,
                lhsEnd: node.leftOperand.endPositionBeforeTrailingTrivia.utf8Offset,
                op: binOp,
                rhsStart: node.rightOperand.positionAfterSkippingLeadingTrivia.utf8Offset,
                rhsEnd: node.rightOperand.endPositionBeforeTrailingTrivia.utf8Offset,
                rhsLeaf: node.rightOperand
            )
        }
        return .visitChildren
    }

    private func inspectFolded(_ folded: FoldedExpr) {
        guard case .binary(let lhs, let opExpr, let rhs) = folded else { return }
        inspectFolded(lhs)
        if let binOp = opExpr.as(BinaryOperatorExprSyntax.self) {
            let rhsLeaf: ExprSyntax?
            if case .leaf(let expr) = rhs {
                rhsLeaf = expr
            } else {
                rhsLeaf = nil
            }
            inspectBinary(
                lhsStart: lhs.utf8Start,
                lhsEnd: lhs.utf8End,
                op: binOp,
                rhsStart: rhs.utf8Start,
                rhsEnd: rhs.utf8End,
                rhsLeaf: rhsLeaf
            )
        }
        inspectFolded(rhs)
    }

    private func inspectBinary(
        lhsStart: Int,
        lhsEnd: Int,
        op: BinaryOperatorExprSyntax,
        rhsStart: Int,
        rhsEnd: Int,
        rhsLeaf: ExprSyntax?
    ) {
        let opText = op.operator.text
        let opPos = op.operator.positionAfterSkippingLeadingTrivia
        let opEndPos = op.operator.endPositionBeforeTrailingTrivia

        if let flipped = Self.comparisonFlips[opText] {
            record(
                at: opPos,
                endPosition: opEndPos,
                kind: .comparison,
                original: opText,
                strippedStatement: currentStrippedStatement,
                action: .binaryOperator(
                    startOffset: lhsStart,
                    endOffset: rhsEnd,
                    lhsStart: lhsStart,
                    lhsEnd: lhsEnd,
                    opStart: opPos.utf8Offset,
                    opEnd: opEndPos.utf8Offset,
                    rhsStart: rhsStart,
                    rhsEnd: rhsEnd,
                    mutatedOperator: flipped
                )
            )
        } else if let flipped = Self.logicFlips[opText] {
            record(
                at: opPos,
                endPosition: opEndPos,
                kind: .logic,
                original: opText,
                strippedStatement: currentStrippedStatement,
                action: .binaryOperator(
                    startOffset: lhsStart,
                    endOffset: rhsEnd,
                    lhsStart: lhsStart,
                    lhsEnd: lhsEnd,
                    opStart: opPos.utf8Offset,
                    opEnd: opEndPos.utf8Offset,
                    rhsStart: rhsStart,
                    rhsEnd: rhsEnd,
                    mutatedOperator: flipped
                )
            )
        } else if Self.oneOperators.contains(opText),
            let rhsExpr = rhsLeaf,
            let intLit = rhsExpr.as(IntegerLiteralExprSyntax.self),
            intLit.literal.text == "1"
        {
            record(
                at: opPos,
                endPosition: intLit.endPositionBeforeTrailingTrivia,
                kind: .one,
                original: "\(opText) 1",
                strippedStatement: currentStrippedStatement,
                action: .dropOne(
                    startOffset: lhsStart,
                    endOffset: rhsEnd,
                    lhsStart: lhsStart,
                    lhsEnd: lhsEnd
                )
            )
        }
    }
}

/// Collects `functionName -> trimmedDescription` for every callable declaration in a source file.
private final class FunctionTextCollector: SyntaxVisitor {
    private var scopeStack: [ScopeEntry] = []
    private var ownerNameStack: [String] = []
    private var pushedImplicitGetterOnBinding: [Bool] = []
    private var pushedImplicitGetterOnSubscript: [Bool] = []
    var texts: [String: String] = [:]

    private var currentName: String {
        scopeStack.map(\.name).joined(separator: ".")
    }

    private static func parameterLabels(_ clause: FunctionParameterClauseSyntax) -> String {
        clause.parameters.map { "\($0.firstName.text):" }.joined()
    }

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(node.name.text))
        return .visitChildren
    }
    override func visitPost(_ node: ProtocolDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        scopeStack.append(.type(MutantFinder.strippedStatement(node.extendedType)))
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = "\(node.name.text)(\(Self.parameterLabels(node.signature.parameterClause)))"
        scopeStack.append(.callable(name: name, isResultBuilder: false))
        texts[currentName, default: ""] += node.trimmedDescription + "\n"
        return .visitChildren
    }
    override func visitPost(_ node: FunctionDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        let mark = node.optionalMark?.text ?? ""
        let name = "init\(mark)(\(Self.parameterLabels(node.signature.parameterClause)))"
        scopeStack.append(.callable(name: name, isResultBuilder: false))
        texts[currentName, default: ""] += node.trimmedDescription + "\n"
        return .visitChildren
    }
    override func visitPost(_ node: InitializerDeclSyntax) { scopeStack.removeLast() }

    override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = "subscript(\(Self.parameterLabels(node.parameterClause)))"
        ownerNameStack.append(name)
        var pushed = false
        if let block = node.accessorBlock, case .getter = block.accessors {
            scopeStack.append(.callable(name: "\(name).get", isResultBuilder: false))
            texts[currentName, default: ""] += node.trimmedDescription + "\n"
            pushed = true
        }
        pushedImplicitGetterOnSubscript.append(pushed)
        return .visitChildren
    }
    override func visitPost(_ node: SubscriptDeclSyntax) {
        if pushedImplicitGetterOnSubscript.removeLast() {
            scopeStack.removeLast()
        }
        ownerNameStack.removeLast()
    }

    override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        let propName = MutantFinder.strippedStatement(node.pattern)
        ownerNameStack.append(propName)
        var pushed = false
        if let block = node.accessorBlock, case .getter = block.accessors {
            scopeStack.append(.callable(name: "\(propName).get", isResultBuilder: false))
            texts[currentName, default: ""] += node.trimmedDescription + "\n"
            pushed = true
        }
        pushedImplicitGetterOnBinding.append(pushed)
        return .visitChildren
    }
    override func visitPost(_ node: PatternBindingSyntax) {
        if pushedImplicitGetterOnBinding.removeLast() {
            scopeStack.removeLast()
        }
        ownerNameStack.removeLast()
    }

    override func visit(_ node: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
        let owner = ownerNameStack.last ?? "accessor"
        scopeStack.append(.callable(name: "\(owner).\(node.accessorSpecifier.text)", isResultBuilder: false))
        texts[currentName, default: ""] += node.trimmedDescription + "\n"
        return .visitChildren
    }
    override func visitPost(_ node: AccessorDeclSyntax) { scopeStack.removeLast() }
}

/// Collects source scopes (functions, initializers, accessors and closure-valued properties)
/// for mapping compiler errors that fall on no mutant's line to their innermost enclosing scope.
private final class ScopeCollector: SyntaxVisitor {
    private let path: String
    private let converter: SourceLocationConverter
    var scopes: [SourceScope] = []

    init(path: String, converter: SourceLocationConverter) {
        self.path = path
        self.converter = converter
        super.init(viewMode: .sourceAccurate)
    }

    private func record(_ node: some SyntaxProtocol) {
        let startPos = node.positionAfterSkippingLeadingTrivia
        let endPos = node.endPositionBeforeTrailingTrivia
        let startLoc = converter.location(for: startPos)
        let endLoc = converter.location(for: endPos)
        scopes.append(
            SourceScope(
                path: path,
                startLine: startLoc.line,
                endLine: max(startLoc.line, endLoc.line),
                utf8Start: startPos.utf8Offset,
                utf8End: endPos.utf8Offset
            )
        )
    }

    private static func isClosureValued(_ expr: ExprSyntax) -> Bool {
        var current = expr
        while true {
            if current.is(ClosureExprSyntax.self) {
                return true
            }
            if let tryExpr = current.as(TryExprSyntax.self) {
                current = tryExpr.expression
            } else if let awaitExpr = current.as(AwaitExprSyntax.self) {
                current = awaitExpr.expression
            } else if let tuple = current.as(TupleExprSyntax.self),
                tuple.elements.count == 1,
                let only = tuple.elements.first
            {
                current = only.expression
            } else if let call = current.as(FunctionCallExprSyntax.self) {
                current = call.calledExpression
            } else {
                return false
            }
        }
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if node.body != nil {
            record(node)
        }
        return .visitChildren
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        if node.body != nil {
            record(node)
        }
        return .visitChildren
    }

    override func visit(_ node: AccessorDeclSyntax) -> SyntaxVisitorContinueKind {
        if node.body != nil {
            record(node)
        }
        return .visitChildren
    }

    override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
        if let block = node.accessorBlock, case .getter = block.accessors {
            record(node)
        }
        return .visitChildren
    }

    override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        let isImplicitGetter: Bool
        if let block = node.accessorBlock, case .getter = block.accessors {
            isImplicitGetter = true
        } else {
            isImplicitGetter = false
        }
        let isClosureProperty = node.initializer.map { Self.isClosureValued($0.value) } ?? false
        if isImplicitGetter || isClosureProperty {
            if let varDecl = node.parent?.parent?.as(VariableDeclSyntax.self),
                varDecl.bindings.count == 1
            {
                record(varDecl)
            } else {
                record(node)
            }
        }
        return .visitChildren
    }
}
