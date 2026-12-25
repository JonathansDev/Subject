# FugueMutate

Proves that a module's tests notice mistakes: it puts one small mistake (a mutant) at a time into the module and runs the tests that reach it. It is a Swift package of its own in `Tools/FugueMutate/`, outside Fugue's `Package.swift`, built and run only in CI, on a copy of the repository that is thrown away afterwards. It depends on nothing but swift-syntax, exactly 604.0.0 (revision `050f1a346fbbac0ca2cfb15a95274f7bd1cf0ccf`), and there only on `SwiftParser` and `SwiftSyntax`. `Package.resolved` is committed.

Everything it prints may be public: progress in numbers, and errors without a path, a name or source text. What names code goes only into the files it writes, which CI seals.

## Mutants

Only `Sources/<Module>/` is changed. Six kinds:

| `kind` | From | To |
|---|---|---|
| `comparison` | `==` `!=` `<` `>=` `>` `<=` | `!=` `==` `>=` `<` `<=` `>` |
| `logic` | `&&` `\|\|` | `\|\|` `&&` |
| `one` | `x + 1` `x - 1` `x &+ 1` `x &- 1` (the literal on the right) | `x` |
| `skip` | a statement that is a call or an assignment, `+= 1` and `-= 1` among them | nothing |
| `return` | the start of a function, method, `get` or closure-free computed property with a body of more than one statement | returns early with the value below |
| `boolean` | `true` `false` | `false` `true` |

An early return gives `false` for `Bool`, `0` for the number types, `""` for `String`, `[]` for an array or set, `[:]` for a dictionary, `nil` for an optional and nothing for `Void`. A function with any other return type, or `some`, gets no `return` mutant.

Never changed: anything inside `#if`, a `Platform/` folder, `defer` or `deinit`; the arguments of `precondition`, `preconditionFailure`, `assert`, `assertionFailure` and `fatalError`, and a statement that is one of those calls; attributes, default arguments, patterns and generic requirements; the value of a global or static `let`. A `let` or `var` declaration is not skipped, but the expression it starts from is changed like any other.

A mutant's `id` is the first 12 hexadecimal digits of the SHA-256 of these, joined by line feeds: path from the repository's root, full name of the enclosing function (types and argument labels included, `file` outside any), kind, the original token, its number among the same kind and token in that function counted from 1, and the innermost enclosing statement without white space and comments. A mutant elsewhere, or a change to another statement, leaves an `id` as it is. The statement's fingerprint is the first 12 digits of the SHA-256 of that same stripped statement.

## Commands

Each takes `--root <folder>`, the copy, and ends with 0, or 2 and a message on standard error when it could not do its work. A mutant that survives is a result, not an error.

| Command | Does |
|---|---|
| `plan --module <Module> --out <plan>` | writes the plan: JSON Lines, one mutant each, ordered by path, line and column. Changes nothing in the copy |
| `build --plan <plan> --out <plan> [--flag <swift build flag>]…` | takes `treatAllWarnings` out of `Package.swift`, writes every mutant into the sources at once, each behind the switch, and builds the tests. A mutant the compiler rejects is taken out and marked, and the build tried again until it succeeds. `--flag` is handed to every `swift build` |
| `trace --module <Module> --out <trace>` | with every mutant off, runs each test of `<Module>Tests` on its own with coverage; writes which lines each ran through, how long it took and whether it passed. A test that fails or records a known issue here is marked and catches nothing later |
| `run --plan <plan> --trace <trace> --generation <name> --out <results> [--share <i>/<n>] [--minutes <n>] [--previous <results>]…` | runs the mutants and writes the results |

- The switch is the variable `FUGUE_MUTANT`, the mutant's number in the plan. Unset or empty, the program behaves as the original. It is read once per process, so a hot loop pays one comparison of two integers.
- `run` takes the mutants whose place in the plan leaves `<i> - 1` when divided by `<n>`. For each it runs, one process per test, the module's own tests that went through the mutant's line, those that caught most mutants so far first, and stops at the first that fails. It sets `FUGUE_TIER=push`.
- A test process that crashes, or runs over three times its time in the trace, at least 30 seconds, is stopped and counts as caught. No test through the line means it survived.
- Results are written as they come, so a stopped run keeps what it has. After `--minutes` no new mutant starts, and the rest are written as `notRun`.
- `--previous` skips a mutant whose `id` and `key` have a `caught` or `survived` there from the same generation, and copies that result. `key` is the SHA-256 of the enclosing function's text, the text of every file that holds a test through the line, and every file in the test target that holds no test.

## Files

One JSON object per line. A plan's:

`number` (from 1), `id`, `path`, `line`, `column` (both from 1, in the original file), `function`, `kind`, `original`, `statement` (the fingerprint), `compiles` (absent before `build`).

A result's: every field of the plan, and `generation`, `result` (`caught`, `survived`, `notCompiled` or `notRun`), `tests` (the tests through the line, named as `swift test list` prints them), `caughtBy` (the test that failed, absent otherwise), `timedOut` (true or absent), `seconds`, `key`.

## Changes that are no mistake

A survivor either gets a test that catches it or an entry in `Tests/<Module>Tests/Mutants/Equivalent.txt`. An entry needs one of these categories and a reason that says why it holds for this statement:

| Category | The mutant changes |
|---|---|
| `speed` | only how fast something runs or how much memory it holds, and the spec's target is still met |
| `same` | nothing: for every value that can reach the statement, both versions give the same result |
| `unreachable` | what happens for a value that cannot get there; the reason names the check that stops it |
| `redundant` | a step whose effect a later step brings about anyway; the reason names that step |
| `unpromised` | something no spec, contract or comment promises, such as the wording of a debug description |

"No test covers it" and "unlikely" are no reasons. A survivor in a rule a spec states is never `unpromised`.

## Example

The tool's own tests hold this file as `Sources/Sample/Sample.swift` and expect exactly these mutants:

```swift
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
```

| Line | Kind | Original |
|---|---|---|
| 3 | `boolean` | `true` |
| 5 | `return` | `Bool` |
| 6 | `comparison` | `>=` |
| 6 | `logic` | `&&` |
| 6 | `boolean` | `false` |
| 7 | `skip` | `+=` |
| 8 | `skip` | `log` |
| 8 | `one` | `+ 1` |
| 9 | `boolean` | `true` |

`log` has one statement outside `#if` and gets no `return`. The `original` of a `skip` is the called name or the assignment's operator, of a `return` the return type as written (`Void` when none is written).
