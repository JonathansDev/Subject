# FugueCI's command line

What the rule tests expect of the `FugueCI` tool. Every subcommand prints its findings on standard output, one per line, and exits with 0 or, where it says so, 1.

| Command | Prints | Exits with 1 |
|---|---|---|
| `coverage --list <Rules.txt> --tests <folder> --benchmarks <folder> --ci <ci.yml> [--acceptance]` | `<Spec> rule <n> has no proof` for each rule without a test, benchmark or CI step | only with `--acceptance`, when a rule has no proof; always when the list holds anything but names and numbers |
| `translations <folder>` | `<catalog path>: <key> has no Traditional Chinese` or `<catalog path>: <key> needs review` | on any finding |
| `rules --tests <folder> --fingerprints <file> --passed-before <file> --passed-now <file> [--acceptance]` | `<path> was changed`, `<path> is missing`, `<path> is not listed`, `<test> no longer passes`, `<test> has never passed` | on any finding; `has never passed` counts only with `--acceptance` |
| `platform <folder>` | `<path>:<line>: <text>` for each `#available`, `@available` or `#if compiler` outside a module's `Platform/` folder | on any finding |
| `report --log <file> --tier <quick, merge or complete> --seconds <n> --target-seconds <n> [--sealed <Spec>]…` | first every `<Spec> rule <n> failed` line of the log with its message, and one such line for each issue Swift Testing recorded in a rule test (below), then the known issues, the measurements and their warnings, then `Tier <tier> took <n> s`; over the target, `Warning: tier <tier> took <n> s, target <n> s`. For a spec named by `--sealed`, a failed line stops at `failed`, without its message or the test's name | never |

- `Rules.txt`: `<Spec>: <first>-<last>`, then for rules proven elsewhere ` | <n> = benchmark <name>` or ` | <n> = ci <step name>`. A benchmark counts when its name stands in a source file under the benchmarks folder, a step when `ci.yml` has a step of that name.
- The fingerprints file is what `shasum -a 256` prints, with paths relative to the tests folder. Every file under a `Rules/` folder there must be listed.
- The two passed files hold one test name per line. Only rule tests matter, the ones whose name is a spec name with its first letter lowercased, then one or more `R<n>`, then a capitalized description (`fugueTextR3R4RoundTrip`); `--passed-before` may name a missing file, and then nothing can have stopped passing.
- `has never passed` looks at the rule tests found in the sources that are not in `--passed-now`.
- `report` reads Swift Testing's own issue lines, `✘ Test <name>(<labels>) recorded an issue[ with <arguments>] at <file>:<line>:<column>: <message>`. When `<name>` is a rule test's, the line becomes `<Spec> rule <n> failed: ` (or `<Spec> rules <n>, <m> failed: `, as `ruleLine(testName:)` in FugueCheck names them) followed by the rest of the line after `✘ Test `, so its message keeps the expected and actual values, the arguments and the place. Swift Testing's other lines are not printed.
- CI's log is public, so the report is all a CI step prints of the tests; the full log is sealed with `Scripts/Seal.swift` under the label `Log` and kept as the run's artifact. `--sealed` names every spec whose module is listed in `Scripts/Core-Paths`, so a sealed module's expected and actual values stay out of the public log.
- CI writes the Actions variable `RULE_FINGERPRINTS` to the fingerprints file.
