import SwiftSyntax

/// Precedence-folded view of a `SequenceExprSyntax` using Swift's standard operator precedence.
/// SwiftParser produces flat `SequenceExprSyntax` lists without folding; folding here avoids
/// depending on `SwiftOperators` while giving exact operand spans for rewriting and `one` checks.
public indirect enum FoldedExpr: Sendable {
    case leaf(ExprSyntax)
    case binary(lhs: FoldedExpr, operatorExpr: ExprSyntax, rhs: FoldedExpr)

    public var utf8Start: Int {
        switch self {
        case .leaf(let expr):
            expr.positionAfterSkippingLeadingTrivia.utf8Offset
        case .binary(let lhs, _, _):
            lhs.utf8Start
        }
    }

    public var utf8End: Int {
        switch self {
        case .leaf(let expr):
            expr.endPositionBeforeTrailingTrivia.utf8Offset
        case .binary(_, _, let rhs):
            rhs.utf8End
        }
    }
}

public enum SequenceFolder {
    private struct PrecedenceInfo {
        let precedence: Int
        let isRightAssociative: Bool
    }

    private static let bitwiseShiftOperators: Set<String> = ["<<", ">>", "&<<", "&>>"]
    private static let multiplicationOperators: Set<String> = ["*", "/", "%", "&*", "&"]
    private static let additionOperators: Set<String> = ["+", "-", "&+", "&-", "|", "^"]
    private static let rangeOperators: Set<String> = ["...", "..<"]
    private static let comparisonOperators: Set<String> = ["<", "<=", ">", ">=", "==", "!=", "===", "!==", "~="]
    public static let compoundAssignmentOperators: Set<String> = [
        "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", "&+=", "&-=", "&*=", "&<<=", "&>>=",
    ]

    public static func fold(_ sequence: SequenceExprSyntax) -> FoldedExpr? {
        let elements = Array(sequence.elements)
        guard !elements.isEmpty else { return nil }
        guard elements.count >= 3, elements.count % 2 == 1 else {
            return .leaf(elements[0])
        }
        var index = 0
        return parseExpression(elements: elements, index: &index, minPrecedence: 0)
    }

    public static func assignmentOperatorText(in expr: ExprSyntax) -> String? {
        if let seq = expr.as(SequenceExprSyntax.self), let folded = fold(seq) {
            if case .binary(_, let opExpr, _) = folded {
                return assignmentOperatorToken(opExpr)
            }
            return nil
        }
        if let infix = expr.as(InfixOperatorExprSyntax.self) {
            return assignmentOperatorToken(infix.operator)
        }
        return nil
    }

    private static func assignmentOperatorToken(_ opExpr: ExprSyntax) -> String? {
        if opExpr.is(AssignmentExprSyntax.self) {
            return "="
        }
        if let binOp = opExpr.as(BinaryOperatorExprSyntax.self) {
            let text = binOp.operator.text
            if compoundAssignmentOperators.contains(text) {
                return text
            }
        }
        return nil
    }

    private static func parseExpression(
        elements: [ExprSyntax],
        index: inout Int,
        minPrecedence: Int
    ) -> FoldedExpr {
        var lhs = FoldedExpr.leaf(elements[index])
        index += 1
        while index < elements.count - 1 {
            let op = elements[index]
            let info = precedenceInfo(for: op)
            guard info.precedence >= minPrecedence else { break }
            index += 1
            let nextMin = info.isRightAssociative ? info.precedence : info.precedence + 1
            let rhs = parseExpression(elements: elements, index: &index, minPrecedence: nextMin)
            lhs = .binary(lhs: lhs, operatorExpr: op, rhs: rhs)
        }
        return lhs
    }

    private static func precedenceInfo(for opExpr: ExprSyntax) -> PrecedenceInfo {
        if opExpr.is(AssignmentExprSyntax.self) {
            return PrecedenceInfo(precedence: 0, isRightAssociative: true)
        }
        if opExpr.is(UnresolvedTernaryExprSyntax.self) || opExpr.is(ArrowExprSyntax.self) {
            return PrecedenceInfo(precedence: 1, isRightAssociative: true)
        }
        if opExpr.is(UnresolvedIsExprSyntax.self) || opExpr.is(UnresolvedAsExprSyntax.self) {
            return PrecedenceInfo(precedence: 7, isRightAssociative: false)
        }
        if let binOp = opExpr.as(BinaryOperatorExprSyntax.self) {
            let text = binOp.operator.text
            if compoundAssignmentOperators.contains(text) {
                return PrecedenceInfo(precedence: 0, isRightAssociative: true)
            }
            if text == "||" {
                return PrecedenceInfo(precedence: 2, isRightAssociative: false)
            }
            if text == "&&" {
                return PrecedenceInfo(precedence: 3, isRightAssociative: false)
            }
            if comparisonOperators.contains(text) {
                return PrecedenceInfo(precedence: 4, isRightAssociative: false)
            }
            if text == "??" {
                return PrecedenceInfo(precedence: 5, isRightAssociative: true)
            }
            if rangeOperators.contains(text) {
                return PrecedenceInfo(precedence: 8, isRightAssociative: false)
            }
            if additionOperators.contains(text) {
                return PrecedenceInfo(precedence: 9, isRightAssociative: false)
            }
            if multiplicationOperators.contains(text) {
                return PrecedenceInfo(precedence: 10, isRightAssociative: false)
            }
            if bitwiseShiftOperators.contains(text) {
                return PrecedenceInfo(precedence: 11, isRightAssociative: false)
            }
        }
        return PrecedenceInfo(precedence: 6, isRightAssociative: false)
    }
}
