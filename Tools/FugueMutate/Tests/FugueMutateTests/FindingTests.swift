import Foundation
import FugueMutateCore
import Testing

@Suite struct FindingTests {
    static let samplePath = "Sources/Sample/Sample.swift"

    static let sampleSource = """
        struct Counter {
            var count = 0
            var isOpen = true

            mutating func add(_ value: Int) -> Bool {
                guard value >= 0 && isOpen else { return false }
                count += value
                log(count + 1)
                return true
            }

            func log(_ number: Int) {
                precondition(number > 0)
                #if DEBUG
                print(number == 1)
                #endif
            }
        }
        """

    @Test func contractSampleProducesExactlyNineMutants() {
        let mutants = MutantFinder.findMutants(in: Self.sampleSource, path: Self.samplePath)
        let summary = mutants.map { "\($0.line):\($0.kind.rawValue):\($0.original)" }
        let expected = [
            "3:boolean:true",
            "5:return:Bool",
            "6:comparison:>=",
            "6:logic:&&",
            "6:boolean:false",
            "7:skip:+=",
            "8:skip:log",
            "8:one:+ 1",
            "9:boolean:true",
        ]
        #expect(summary == expected)
        #expect(mutants.map(\.number) == Array(1...9))
        #expect(mutants[0].function == "file")
        for index in 1..<9 {
            #expect(mutants[index].function == "Counter.add(_:)")
        }
    }

    @Test func comparisonOperatorsAllFound() {
        let source = """
            func compare(_ a: Int, _ b: Int) -> [Bool] {
                [a == b, a != b, a < b, a >= b, a > b, a <= b]
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/C.swift")
            .filter { $0.kind == .comparison }
        #expect(mutants.map(\.original) == ["==", "!=", "<", ">=", ">", "<="])
    }

    @Test func logicOperatorsAllFound() {
        let source = """
            func combine(_ a: Bool, _ b: Bool, _ c: Bool) -> Bool {
                (a && b) || c
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/L.swift")
            .filter { $0.kind == .logic }
        #expect(mutants.map(\.original) == ["&&", "||"])
    }

    @Test func oneOperatorsAllFoundAndPrecedenceRespected() {
        let source = """
            func step(_ x: Int) -> [Int] {
                [x + 1, x - 1, x &+ 1, x &- 1, 1 + x, x + 2, x + 1 * 2]
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/O.swift")
            .filter { $0.kind == .one }
        #expect(mutants.map(\.original) == ["+ 1", "- 1", "&+ 1", "&- 1"])
    }

    @Test func skipCallsAndAssignmentsFound() {
        let source = """
            struct Box {
                var value = 0
                mutating func work(_ delta: Int) {
                    value = delta
                    value += 1
                    value -= 1
                    helper()
                    self.notify()
                    let keep = delta
                    _ = keep
                }
                func helper() {}
                func notify() {}
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/S.swift")
            .filter { $0.kind == .skip }
        #expect(mutants.map(\.original) == ["=", "+=", "-=", "helper", "notify", "="])
    }

    @Test func returnMutantsMatchSupportedTypesOnly() {
        let source = """
            struct Custom {}
            struct Sample {
                func rVoid() { var x = 1; x += 1 }
                func rBool() -> Bool { var x = 1; x += 1; return true }
                func rInt() -> Int { var x = 1; x += 1; return x }
                func rDouble() -> Double { var x = 1; x += 1; return Double(x) }
                func rString() -> String { var x = 1; x += 1; return "a" }
                func rArray() -> [Int] { var x = 1; x += 1; return [x] }
                func rSet() -> Set<Int> { var x = 1; x += 1; return [x] }
                func rDict() -> [String: Int] { var x = 1; x += 1; return ["a": x] }
                func rOpt() -> Int? { var x = 1; x += 1; return x }
                func rCustom() -> Custom { var x = 1; x += 1; return Custom() }
                func rSome() -> some Equatable { var x = 1; x += 1; return x }
                func singleStmt() -> Bool { return true }
                var computed: Int {
                    var x = 1
                    x += 1
                    return x
                }
                var explicitGet: String {
                    get {
                        var x = 1
                        x += 1
                        return "\\(x)"
                    }
                }
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/R.swift")
            .filter { $0.kind == .return }
        #expect(
            mutants.map { "\($0.function):\($0.original)" } == [
                "Sample.rVoid():Void",
                "Sample.rBool():Bool",
                "Sample.rInt():Int",
                "Sample.rDouble():Double",
                "Sample.rString():String",
                "Sample.rArray():[Int]",
                "Sample.rSet():Set<Int>",
                "Sample.rDict():[String: Int]",
                "Sample.rOpt():Int?",
                "Sample.computed.get:Int",
                "Sample.explicitGet.get:String",
            ]
        )
    }

    @Test func booleanLiteralsFound() {
        let source = """
            func flags() -> (Bool, Bool) {
                (true, false)
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/B.swift")
            .filter { $0.kind == .boolean }
        #expect(mutants.map(\.original) == ["true", "false"])
    }

    @Test func neverChangedConstructsProduceZeroMutants() {
        let source = """
            let globalFlag = true && false

            @available(*, deprecated, message: "old")
            final class Guarded<T> where T: Equatable {
                static let staticFlag = true || (1 == 1)

                func checkPrecondition(_ flag: Bool = true, _ count: Int = 1 + 1) {
                    precondition(count > 0 && flag)
                }

                func checkPreconditionFailure() {
                    preconditionFailure("bad")
                }

                func checkAssert(_ count: Int) {
                    assert(count >= 0)
                }

                func checkAssertionFailure() {
                    assertionFailure("bad")
                }

                func checkFatalError() {
                    fatalError("stop")
                }

                func checkDefer() {
                    defer {
                        var x = true
                        _ = x == false
                    }
                }

                func checkIfConfig() {
                    #if DEBUG
                    var y = true
                    _ = y == false
                    #endif
                }

                func checkPattern(_ x: Bool) {
                    switch x {
                    case true:
                        break
                    case false:
                        break
                    }
                }

                deinit {
                    var z = true
                    _ = z == false
                }
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/Excluded.swift")
        #expect(mutants.isEmpty)

        let platformMutants = MutantFinder.findMutants(
            in: Self.sampleSource,
            path: "Sources/Sample/Platform/macOS26.swift"
        )
        #expect(platformMutants.isEmpty)
    }

    @Test func letDeclarationNotSkippedButInitializerIsMutated() {
        let source = """
            func check(_ a: Int) -> Bool {
                let ok = a > 0 && true
                return ok
            }
            """
        let mutants = MutantFinder.findMutants(in: source, path: "Sources/S/Let.swift")
        #expect(mutants.filter { $0.kind == .skip }.isEmpty)
        #expect(mutants.map { "\($0.kind.rawValue):\($0.original)" } == [
            "return:Bool",
            "comparison:>",
            "logic:&&",
            "boolean:true",
        ])
    }

    @Test func idStaysWhenCodeMovesOrAnotherStatementChangesAndChangesWithOwnStatement() {
        let movedSource = "\n\n// Added header comment\n\n" + Self.sampleSource
        let baseMutants = MutantFinder.findMutants(in: Self.sampleSource, path: Self.samplePath)
        let movedMutants = MutantFinder.findMutants(in: movedSource, path: Self.samplePath)
        #expect(baseMutants.map(\.id) == movedMutants.map(\.id))
        #expect(baseMutants.map(\.statement) == movedMutants.map(\.statement))

        let otherChangedSource = Self.sampleSource.replacingOccurrences(
            of: "count += value",
            with: "count += value * 2"
        )
        let otherChanged = MutantFinder.findMutants(in: otherChangedSource, path: Self.samplePath)
        #expect(otherChanged.count == baseMutants.count)
        // Mutant index 5 (line 7, `count += value`) changed its own statement; all others stay identical.
        #expect(otherChanged[5].id != baseMutants[5].id)
        #expect(otherChanged[5].statement != baseMutants[5].statement)
        for index in baseMutants.indices where index != 5 {
            #expect(otherChanged[index].id == baseMutants[index].id)
            #expect(otherChanged[index].statement == baseMutants[index].statement)
        }
    }

    @Test func skipMutantsInsideStatementIfAndSwitchButNotValueExpressions() {
        let statementSource = """
            struct Control {
                var count = 0
                func start() {}
                func step() {}
                func finish() {}

                mutating func singleIf(_ ready: Bool) {
                    if ready {
                        start()
                    }
                }

                mutating func singleIfElse(_ ready: Bool) {
                    if ready {
                        start()
                    } else {
                        finish()
                    }
                }

                mutating func runCalls(_ ready: Bool, _ more: Bool, _ mode: Int) {
                    if ready {
                        start()
                    } else if more {
                        step()
                    } else {
                        finish()
                    }
                    switch mode {
                    case 0:
                        start()
                    default:
                        finish()
                    }
                }

                mutating func runAssignments(_ ready: Bool, _ more: Bool, _ mode: Int) {
                    if ready {
                        count = 1
                    } else if more {
                        count = 2
                    } else {
                        count = 3
                    }
                    switch mode {
                    case 0:
                        count = 4
                    default:
                        count = 5
                    }
                }
            }
            """
        let statementMutants = MutantFinder.findMutants(in: statementSource, path: "Sources/S/Control.swift")
            .filter { $0.kind == .skip }
        #expect(
            statementMutants.map { "\($0.function):\($0.original)" } == [
                "Control.singleIf(_:):start",
                "Control.singleIfElse(_:):start",
                "Control.singleIfElse(_:):finish",
                "Control.runCalls(_:_:_:):start",
                "Control.runCalls(_:_:_:):step",
                "Control.runCalls(_:_:_:):finish",
                "Control.runCalls(_:_:_:):start",
                "Control.runCalls(_:_:_:):finish",
                "Control.runAssignments(_:_:_:):=",
                "Control.runAssignments(_:_:_:):=",
                "Control.runAssignments(_:_:_:):=",
                "Control.runAssignments(_:_:_:):=",
                "Control.runAssignments(_:_:_:):=",
            ]
        )

        let expressionSource = """
            struct ValueControl {
                func f() -> Int { 1 }
                func g() -> Int { 2 }

                func assignFromIf(_ a: Bool) -> Int {
                    let x = if a { f() } else { g() }
                    return x
                }

                func returnSwitch(_ v: Int) -> Int {
                    return switch v {
                    case 0: f()
                    default: g()
                    }
                }

                func wholeBodyIf(_ a: Bool) -> Int {
                    if a {
                        f()
                    } else {
                        g()
                    }
                }

                var computedIf: Int {
                    if true {
                        f()
                    } else {
                        g()
                    }
                }

                func closureIf(_ a: Bool) -> Int {
                    let pick: (Bool) -> Int = { flag in
                        if flag {
                            f()
                        } else {
                            g()
                        }
                    }
                    return pick(a)
                }
            }
            """
        let expressionSkips = MutantFinder.findMutants(in: expressionSource, path: "Sources/S/ValueControl.swift")
            .filter { $0.kind == .skip }
        #expect(expressionSkips.isEmpty)
    }
}
