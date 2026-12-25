import Foundation

public struct BuildSummary: Sendable, Equatable {
    public let plan: [PlannedMutant]
    public let builds: Int
    public let compiledCount: Int
    public let notCompiledCount: Int
}

public struct CompilerDiagnostic: Sendable, Equatable {
    public let relativePath: String?
    public let line: Int

    public init(relativePath: String?, line: Int) {
        self.relativePath = relativePath
        self.line = line
    }
}

/// Applies all mutants behind switches, strips `treatAllWarnings` from `Package.swift`,
/// builds the test target with coverage enabled, and isolates mutants the compiler rejects:
/// 1. Any error on a mutant's line suspects every active mutant whose span covers that line;
///    any error on no mutant's line suspects every active mutant in the innermost function,
///    initializer, accessor or closure-valued property around it. All suspects across all errors
///    are removed at once and rebuilt until the build succeeds.
/// 2. Suspects are put back in parallel rounds: each round adds at most one suspect per error
///    line and at most one per off-line error scope. A suspect uniquely blamed by an error on its
///    own line or scope is rejected for good; innocent suspects stay; an error that could belong
///    to two or more suspects of one round condemns neither and separates them into later rounds.
/// 3. Binary halving runs only when an error lies in no function of any file in the plan (or when
///    no active mutant remains in the error's line or scope).
///
/// Build bound:
/// - Let `K` be the maximum number of suspects on any single error line or inside any single
///   off-line error scope across the module, and `w` the number of Phase-1 suspect waves
///   (typically `w = 1`).
/// - For line- and scope-mapped errors with no cross-locus ambiguity, Phase 1 takes `w + 1` builds
///   and Phase 2 takes at most `K` round builds (plus at most `1` confirmation build when staggered
///   guilty positions leave the final surviving set unbuilt), for at most `K + w + 2` builds
///   (`K + 2` when the final surviving set was already built green, `K + 3` with staggered failures).
///   This follows `K`, independent of the number of lines, functions, files, or total mutants `M`.
/// - When an unscoped error triggers binary halving over `N` active mutants (`k` guilty), halving
///   adds at most `1 + min(2N - 1, 1 + 2k * ceil(log2(max(N, 2))))` builds.
public struct MutantBuilder: Sendable {
    private struct LineKey: Hashable {
        let path: String
        let line: Int
    }

    private struct IDPair: Hashable {
        let first: String
        let second: String

        init(_ a: String, _ b: String) {
            if a <= b {
                self.first = a
                self.second = b
            } else {
                self.first = b
                self.second = a
            }
        }
    }

    private let runner: any ProcessRunning
    private let swiftExecutable: String

    public init(runner: any ProcessRunning, swiftExecutable: String = "/usr/bin/swift") {
        self.runner = runner
        self.swiftExecutable = swiftExecutable
    }

    public func build(
        root: String,
        plan: [PlannedMutant],
        flags: [String],
        logURL: URL?
    ) throws -> BuildSummary {
        let rootURL = URL(filePath: root).standardizedFileURL
        try stripTreatAllWarnings(in: rootURL)
        try writeSwitchFiles(in: rootURL, plan: plan)

        // Read every source file referenced by the plan and compute its AST sites and scopes once.
        let paths = Array(Set(plan.map(\.path))).sorted()
        var originalSources: [String: String] = [:]
        var sitesByPath: [String: [MutantSite]] = [:]
        var scopesByPath: [String: [SourceScope]] = [:]
        var planByPath: [String: [PlannedMutant]] = [:]
        var siteByID: [String: MutantSite] = [:]
        var planIndexByID: [String: Int] = [:]
        planIndexByID.reserveCapacity(plan.count)
        for (index, mutant) in plan.enumerated() {
            planIndexByID[mutant.id] = index
        }
        for path in paths {
            let fileURL = rootURL.appending(path: path)
            let source: String
            do {
                source = try String(contentsOf: fileURL, encoding: .utf8)
            } catch {
                throw MutateToolError(
                    publicMessage: "Could not read a source file for building.",
                    detailMessage: "Failed to read \(path): \(error)"
                )
            }
            originalSources[path] = source
            let sites = MutantFinder.findSites(in: source, path: path)
            sitesByPath[path] = sites
            scopesByPath[path] = MutantFinder.findScopes(in: source, path: path)
            planByPath[path] = plan.filter { $0.path == path }
            for site in sites {
                siteByID[site.mutant.id] = site
            }
        }

        // Track which mutant IDs are currently active on disk and which have been eliminated.
        var activeIDsByPath: [String: Set<String>] = [:]
        var writtenIDsByPath: [String: Set<String>] = [:]
        var notCompiledIDs: Set<String> = []
        for path in paths {
            let unrewritable = MutantRewriter.unrewritableIDs(
                in: originalSources[path] ?? "",
                sites: sitesByPath[path] ?? []
            )
            notCompiledIDs.formUnion(unrewritable)
            activeIDsByPath[path] = Set((planByPath[path] ?? []).map(\.id)).subtracting(unrewritable)
        }

        var lastGreenActive: [String: Set<String>]?
        var failedStates: Set<[String: Set<String>]> = []
        var pendingSuspectIDs: Set<String> = []
        var knownErrorLines: Set<LineKey> = []
        var knownErrorScopes: Set<SourceScope> = []
        var separatedPairs: Set<IDPair> = []
        var buildCount = 0

        func innermostScope(in path: String, line: Int) -> SourceScope? {
            (scopesByPath[path] ?? [])
                .filter { $0.contains(line: line) }
                .min { lhs, rhs in
                    let lhsSpan = lhs.utf8End - lhs.utf8Start
                    let rhsSpan = rhs.utf8End - rhs.utf8Start
                    if lhsSpan != rhsSpan { return lhsSpan < rhsSpan }
                    return lhs.utf8Start > rhs.utf8Start
                }
        }

        func syncFiles(_ desired: [String: Set<String>]) throws {
            for path in paths {
                let ids = desired[path] ?? []
                if writtenIDsByPath[path] == ids { continue }
                let source = originalSources[path] ?? ""
                let sites = sitesByPath[path] ?? []
                let subset = (planByPath[path] ?? []).filter { ids.contains($0.id) }
                let rewritten = MutantRewriter.rewrite(source: source, sites: sites, plan: subset)
                let fileURL = rootURL.appending(path: path)
                do {
                    try rewritten.write(to: fileURL, atomically: true, encoding: .utf8)
                } catch {
                    throw MutateToolError(
                        publicMessage: "Could not write a mutated source file.",
                        detailMessage: "Failed to write \(path): \(error)"
                    )
                }
                writtenIDsByPath[path] = ids
            }
        }

        func runBuild(with desired: [String: Set<String>]) throws -> ProcessOutcome {
            try syncFiles(desired)
            buildCount += 1
            let request = ProcessRequest(
                executable: swiftExecutable,
                arguments: ["build", "--build-tests", "--enable-code-coverage"] + flags,
                workingDirectory: rootURL.path(percentEncoded: false)
            )
            let outcome = try runner.run(request)
            appendLog(
                "== Build #\(buildCount) (exit \(outcome.exitCode))\n\(outcome.output)\n",
                to: logURL
            )
            if outcome.exitCode == 0 {
                lastGreenActive = desired
            } else {
                failedStates.insert(desired)
            }
            return outcome
        }

        // Binary-search halving to isolate every guilty mutant within `candidates`
        // while keeping `knownGood` active in the same file(s) and `baseOtherFiles` active elsewhere.
        func isolateGuilty(
            candidates: [PlannedMutant],
            knownGood: [PlannedMutant],
            baseOtherFiles: [String: Set<String>]
        ) throws -> [PlannedMutant] {
            if candidates.isEmpty { return [] }
            if candidates.count == 1 {
                let guilty = candidates[0]
                notCompiledIDs.insert(guilty.id)
                appendLog("Isolated non-compiling mutant \(guilty.id) (\(guilty.path):\(guilty.line))\n", to: logURL)
                return []
            }
            let mid = candidates.count / 2
            let left = Array(candidates[..<mid])
            let right = Array(candidates[mid...])

            let leftState = Self.combining(baseOtherFiles, with: knownGood + left)
            let leftOutcome = try runBuild(with: leftState)
            if leftOutcome.exitCode == 0 {
                // Every mutant in `left` compiles cleanly; the fault lies in `right`.
                let goodRight = try isolateGuilty(
                    candidates: right,
                    knownGood: knownGood + left,
                    baseOtherFiles: baseOtherFiles
                )
                return left + goodRight
            }

            // `left` has at least one guilty mutant. Isolate it first, then check `right`.
            let goodLeft = try isolateGuilty(
                candidates: left,
                knownGood: knownGood,
                baseOtherFiles: baseOtherFiles
            )
            let combinedState = Self.combining(baseOtherFiles, with: knownGood + goodLeft + right)
            let rightOutcome = try runBuild(with: combinedState)
            if rightOutcome.exitCode == 0 {
                return goodLeft + right
            }
            let goodRight = try isolateGuilty(
                candidates: right,
                knownGood: knownGood + goodLeft,
                baseOtherFiles: baseOtherFiles
            )
            return goodLeft + goodRight
        }

        // Main loop: Phase 1 reaches a green baseline by suspecting line/scope mutants (with
        // halving only for errors outside any function in the plan); Phase 2 puts suspects back
        // in parallel rounds until none remain and the final surviving set has built green.
        while true {
            if lastGreenActive != activeIDsByPath {
                while true {
                    let outcome = try runBuild(with: activeIDsByPath)
                    if outcome.exitCode == 0 {
                        break
                    }

                    let diagnostics = Self.parseErrorDiagnostics(
                        output: outcome.output,
                        root: rootURL.path(percentEncoded: false),
                        knownPaths: Set(paths)
                    )

                    // 1. Suspect active mutants on error lines, or in the innermost enclosing scope
                    //    when an error falls on no active mutant's line.
                    var newSuspects: Set<String> = []
                    var errorFilesInPlan: Set<String> = []
                    for diag in diagnostics {
                        guard let path = diag.relativePath else { continue }
                        errorFilesInPlan.insert(path)
                        let activeIDs = activeIDsByPath[path] ?? []
                        let onLine = (sitesByPath[path] ?? []).filter { site in
                            activeIDs.contains(site.mutant.id)
                                && diag.line >= site.startLine
                                && diag.line <= site.endLine
                        }
                        if !onLine.isEmpty {
                            knownErrorLines.insert(LineKey(path: path, line: diag.line))
                            newSuspects.formUnion(onLine.map(\.mutant.id))
                        } else if let scope = innermostScope(in: path, line: diag.line) {
                            let inScope = (sitesByPath[path] ?? []).filter { site in
                                activeIDs.contains(site.mutant.id) && scope.contains(site)
                            }
                            if !inScope.isEmpty {
                                knownErrorScopes.insert(scope)
                                newSuspects.formUnion(inScope.map(\.mutant.id))
                            }
                        }
                    }

                    if !newSuspects.isEmpty {
                        for path in paths {
                            activeIDsByPath[path]?.subtract(newSuspects)
                        }
                        pendingSuspectIDs.formUnion(newSuspects)
                        appendLog(
                            "Suspected \(newSuspects.count) mutant(s): \(newSuspects.sorted().joined(separator: ", "))\n",
                            to: logURL
                        )
                        continue
                    }

                    // 3. Unscoped error: lies in no function of a file in the plan (or no active
                    //    mutant remains in its line/scope). Fall back to binary halving.
                    let anyActive = activeIDsByPath.values.contains { !$0.isEmpty }
                    if !anyActive {
                        throw MutateToolError(
                            publicMessage: "The unmutated sources did not build.",
                            detailMessage: "Build failed with zero active mutants."
                        )
                    }

                    let targetFiles = errorFilesInPlan.filter { !(activeIDsByPath[$0]?.isEmpty ?? true) }.sorted()
                    if !targetFiles.isEmpty {
                        var baseState = activeIDsByPath
                        for file in targetFiles {
                            baseState[file] = []
                        }
                        for file in targetFiles {
                            let candidates = (planByPath[file] ?? []).filter { activeIDsByPath[file]?.contains($0.id) == true }
                            let baseline = try runBuild(with: baseState)
                            if baseline.exitCode != 0 {
                                let allActive = plan.filter { activeIDsByPath[$0.path]?.contains($0.id) == true }
                                let emptyState = Dictionary(uniqueKeysWithValues: paths.map { ($0, Set<String>()) })
                                let cleanCheck = try runBuild(with: emptyState)
                                if cleanCheck.exitCode != 0 {
                                    throw MutateToolError(
                                        publicMessage: "The unmutated sources did not build.",
                                        detailMessage: "Build failed with all mutants disabled."
                                    )
                                }
                                let survivors = try isolateGuilty(
                                    candidates: allActive,
                                    knownGood: [],
                                    baseOtherFiles: emptyState
                                )
                                activeIDsByPath = Self.combining(emptyState, with: survivors)
                                break
                            }
                            let good = try isolateGuilty(
                                candidates: candidates,
                                knownGood: [],
                                baseOtherFiles: baseState
                            )
                            let goodIDs = Set(good.map(\.id))
                            activeIDsByPath[file] = goodIDs
                            baseState[file] = goodIDs
                        }
                    } else {
                        let emptyState = Dictionary(uniqueKeysWithValues: paths.map { ($0, Set<String>()) })
                        let cleanCheck = try runBuild(with: emptyState)
                        if cleanCheck.exitCode != 0 {
                            throw MutateToolError(
                                publicMessage: "The unmutated sources did not build.",
                                detailMessage: "Build failed with all mutants disabled."
                            )
                        }
                        let allActive = plan.filter { activeIDsByPath[$0.path]?.contains($0.id) == true }
                        let survivors = try isolateGuilty(
                            candidates: allActive,
                            knownGood: [],
                            baseOtherFiles: emptyState
                        )
                        activeIDsByPath = Self.combining(emptyState, with: survivors)
                    }
                }
            }

            if pendingSuspectIDs.isEmpty {
                break
            }

            // 2. Put suspects back in parallel rounds (at most one per error line and per off-line
            //    error scope). An error that could match two suspects in a round condemns neither.
            while !pendingSuspectIDs.isEmpty {
                let pendingSites = pendingSuspectIDs
                    .sorted { (planIndexByID[$0] ?? Int.max) < (planIndexByID[$1] ?? Int.max) }
                    .compactMap { siteByID[$0] }
                guard !pendingSites.isEmpty else {
                    pendingSuspectIDs.removeAll()
                    break
                }

                let batch = Self.selectRoundBatch(
                    from: pendingSites,
                    knownErrorLines: knownErrorLines,
                    knownErrorScopes: knownErrorScopes,
                    separatedPairs: separatedPairs
                )
                let batchIDs = Set(batch.map(\.mutant.id))
                let trialState = Self.adding(batch, to: activeIDsByPath)

                if batch.count == 1, activeIDsByPath == lastGreenActive, failedStates.contains(trialState) {
                    let guiltyID = batch[0].mutant.id
                    notCompiledIDs.insert(guiltyID)
                    pendingSuspectIDs.remove(guiltyID)
                    appendLog("Confirmed non-compiling mutant \(guiltyID) from prior failed build\n", to: logURL)
                    continue
                }

                let outcome = try runBuild(with: trialState)
                if outcome.exitCode == 0 {
                    activeIDsByPath = trialState
                    pendingSuspectIDs.subtract(batchIDs)
                    continue
                }

                let diagnostics = Self.parseErrorDiagnostics(
                    output: outcome.output,
                    root: rootURL.path(percentEncoded: false),
                    knownPaths: Set(paths)
                )
                var guiltyIDs: Set<String> = []
                var ambiguousIDs: Set<String> = []
                var hasUnattributedForeignError = false

                if diagnostics.isEmpty {
                    if batch.count == 1 && activeIDsByPath == lastGreenActive {
                        guiltyIDs.insert(batch[0].mutant.id)
                    } else if batch.count > 1 {
                        ambiguousIDs.formUnion(batchIDs)
                        Self.recordSeparatedPairs(batch, into: &separatedPairs)
                    } else {
                        hasUnattributedForeignError = true
                        ambiguousIDs.insert(batch[0].mutant.id)
                    }
                } else {
                    for diag in diagnostics {
                        if let path = diag.relativePath {
                            let onLine = batch.filter {
                                $0.mutant.path == path && diag.line >= $0.startLine && diag.line <= $0.endLine
                            }
                            if !onLine.isEmpty {
                                knownErrorLines.insert(LineKey(path: path, line: diag.line))
                                if onLine.count == 1 {
                                    guiltyIDs.insert(onLine[0].mutant.id)
                                } else {
                                    ambiguousIDs.formUnion(onLine.map(\.mutant.id))
                                    Self.recordSeparatedPairs(onLine, into: &separatedPairs)
                                }
                                continue
                            }

                            if let scope = innermostScope(in: path, line: diag.line) {
                                let inScope = batch.filter { scope.contains($0) }
                                if !inScope.isEmpty {
                                    knownErrorScopes.insert(scope)
                                    if inScope.count == 1 {
                                        guiltyIDs.insert(inScope[0].mutant.id)
                                    } else {
                                        ambiguousIDs.formUnion(inScope.map(\.mutant.id))
                                        Self.recordSeparatedPairs(inScope, into: &separatedPairs)
                                    }
                                    continue
                                }
                            }
                        }

                        if batch.count == 1 && activeIDsByPath == lastGreenActive {
                            guiltyIDs.insert(batch[0].mutant.id)
                        } else if batch.count > 1 {
                            ambiguousIDs.formUnion(batchIDs)
                            Self.recordSeparatedPairs(batch, into: &separatedPairs)
                        } else {
                            hasUnattributedForeignError = true
                            ambiguousIDs.insert(batch[0].mutant.id)
                        }
                    }
                }

                let undecidedIDs = ambiguousIDs.subtracting(guiltyIDs)
                let stayingIDs = batchIDs.subtracting(guiltyIDs).subtracting(undecidedIDs)

                notCompiledIDs.formUnion(guiltyIDs)
                for site in batch where stayingIDs.contains(site.mutant.id) {
                    activeIDsByPath[site.mutant.path, default: []].insert(site.mutant.id)
                }
                pendingSuspectIDs.subtract(guiltyIDs)
                pendingSuspectIDs.subtract(stayingIDs)

                if !guiltyIDs.isEmpty {
                    appendLog(
                        "Rejected \(guiltyIDs.count) mutant(s) in round: \(guiltyIDs.sorted().joined(separator: ", "))\n",
                        to: logURL
                    )
                }

                if hasUnattributedForeignError && guiltyIDs.isEmpty && stayingIDs.isEmpty {
                    break
                }
            }
        }

        // Ensure the final disk state matches the surviving active mutants.
        try syncFiles(activeIDsByPath)

        let updatedPlan = plan.map { mutant in
            mutant.withCompiles(!notCompiledIDs.contains(mutant.id))
        }
        let compiledCount = updatedPlan.filter { $0.compiles == true }.count
        let notCompiledCount = updatedPlan.count - compiledCount
        return BuildSummary(
            plan: updatedPlan,
            builds: buildCount,
            compiledCount: compiledCount,
            notCompiledCount: notCompiledCount
        )
    }

    private static func selectRoundBatch(
        from pending: [MutantSite],
        knownErrorLines: Set<LineKey>,
        knownErrorScopes: Set<SourceScope>,
        separatedPairs: Set<IDPair>
    ) -> [MutantSite] {
        var errorLinesByPath: [String: [Int]] = [:]
        for key in knownErrorLines {
            errorLinesByPath[key.path, default: []].append(key.line)
        }
        var errorScopesByPath: [String: [SourceScope]] = [:]
        for scope in knownErrorScopes {
            errorScopesByPath[scope.path, default: []].append(scope)
        }

        var batch: [MutantSite] = []
        var usedLines: Set<LineKey> = []
        var usedScopes: Set<SourceScope> = []

        for site in pending {
            let path = site.mutant.path
            let siteLines: [LineKey] = (errorLinesByPath[path] ?? []).compactMap { line in
                (line >= site.startLine && line <= site.endLine) ? LineKey(path: path, line: line) : nil
            }
            let siteScopes: [SourceScope] = (errorScopesByPath[path] ?? []).filter { scope in
                scope.contains(site)
            }

            if siteLines.contains(where: { usedLines.contains($0) }) { continue }
            if siteScopes.contains(where: { usedScopes.contains($0) }) { continue }
            if batch.contains(where: { separatedPairs.contains(IDPair(site.mutant.id, $0.mutant.id)) }) {
                continue
            }

            batch.append(site)
            usedLines.formUnion(siteLines)
            usedScopes.formUnion(siteScopes)
        }
        return batch
    }

    private static func recordSeparatedPairs(_ sites: [MutantSite], into pairs: inout Set<IDPair>) {
        guard sites.count >= 2 else { return }
        for i in 0..<(sites.count - 1) {
            for j in (i + 1)..<sites.count {
                pairs.insert(IDPair(sites[i].mutant.id, sites[j].mutant.id))
            }
        }
    }

    private static func adding(
        _ sites: [MutantSite],
        to base: [String: Set<String>]
    ) -> [String: Set<String>] {
        var result = base
        for site in sites {
            result[site.mutant.path, default: []].insert(site.mutant.id)
        }
        return result
    }

    public static func parseErrorDiagnostics(
        output: String,
        root: String,
        knownPaths: Set<String>
    ) -> [CompilerDiagnostic] {
        let normalizedRoot = URL(filePath: root).standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let rawRoot = URL(filePath: root).standardizedFileURL.path(percentEncoded: false)
        let prefixes = Array(Set([
            normalizedRoot.hasSuffix("/") ? normalizedRoot : normalizedRoot + "/",
            rawRoot.hasSuffix("/") ? rawRoot : rawRoot + "/",
            "/private" + (rawRoot.hasSuffix("/") ? rawRoot : rawRoot + "/"),
        ]))

        var results: [CompilerDiagnostic] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            var line = Self.stripTerminalEscapes(String(rawLine))
                .trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("`- ") {
                line = String(line.dropFirst(3))
            }
            guard let errorMarker = line.range(of: ": error:") else { continue }
            let locationPart = String(line[..<errorMarker.lowerBound])
            let parts = locationPart.split(separator: ":")
            guard parts.count >= 2 else { continue }
            let lineNumber: Int?
            let fileEndIndex: Int
            if parts.count >= 3, Int(parts[parts.count - 1]) != nil, let parsedLine = Int(parts[parts.count - 2]) {
                lineNumber = parsedLine
                fileEndIndex = parts.count - 2
            } else if let parsedLine = Int(parts[parts.count - 1]) {
                lineNumber = parsedLine
                fileEndIndex = parts.count - 1
            } else {
                continue
            }
            guard let parsedLine = lineNumber else { continue }
            let rawPath = parts[..<fileEndIndex].joined(separator: ":")
            let relative = resolveRelativePath(rawPath, prefixes: prefixes, knownPaths: knownPaths)
            results.append(CompilerDiagnostic(relativePath: relative, line: parsedLine))
        }
        return results
    }

    /// Removes ANSI SGR colour codes (`ESC [ ... m`) and OSC 8 hyperlinks (`ESC ]8;; ... ESC \`).
    public static func stripTerminalEscapes(_ text: String) -> String {
        guard text.contains("\u{001B}") else { return text }
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        output.reserveCapacity(scalars.count)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "\u{001B}" {
                if i + 1 < scalars.count, scalars[i + 1] == "[" {
                    var j = i + 2
                    while j < scalars.count {
                        let value = scalars[j].value
                        if (value >= 0x30 && value <= 0x39) || value == 0x3B {
                            j += 1
                        } else {
                            break
                        }
                    }
                    if j < scalars.count, scalars[j] == "m" {
                        i = j + 1
                        continue
                    }
                }
                if i + 4 < scalars.count,
                    scalars[i + 1] == "]",
                    scalars[i + 2] == "8",
                    scalars[i + 3] == ";",
                    scalars[i + 4] == ";"
                {
                    var j = i + 5
                    var closed = false
                    while j < scalars.count {
                        if scalars[j] == "\u{001B}", j + 1 < scalars.count, scalars[j + 1] == "\\" {
                            i = j + 2
                            closed = true
                            break
                        }
                        if scalars[j] == "\u{0007}" {
                            i = j + 1
                            closed = true
                            break
                        }
                        j += 1
                    }
                    if closed {
                        continue
                    }
                }
            }
            output.append(scalars[i])
            i += 1
        }
        return String(output)
    }

    private static func resolveRelativePath(
        _ rawPath: String,
        prefixes: [String],
        knownPaths: Set<String>
    ) -> String? {
        if knownPaths.contains(rawPath) {
            return rawPath
        }
        for prefix in prefixes where rawPath.hasPrefix(prefix) {
            let candidate = String(rawPath.dropFirst(prefix.count))
            if knownPaths.contains(candidate) {
                return candidate
            }
        }
        for known in knownPaths where rawPath.hasSuffix("/" + known) {
            return known
        }
        return nil
    }

    private static func combining(
        _ base: [String: Set<String>],
        with mutants: [PlannedMutant]
    ) -> [String: Set<String>] {
        var result = base
        for mutant in mutants {
            result[mutant.path, default: []].insert(mutant.id)
        }
        return result
    }

    private func stripTreatAllWarnings(in rootURL: URL) throws {
        let manifestURL = rootURL.appending(path: "Package.swift")
        guard FileManager.default.fileExists(atPath: manifestURL.path(percentEncoded: false)) else {
            return
        }
        do {
            let original = try String(contentsOf: manifestURL, encoding: .utf8)
            let updated = MutantRewriter.removeTreatAllWarnings(from: original)
            if updated != original {
                try updated.write(to: manifestURL, atomically: true, encoding: .utf8)
            }
        } catch {
            throw MutateToolError(
                publicMessage: "Could not update Package.swift.",
                detailMessage: "Failed to strip treatAllWarnings from Package.swift: \(error)"
            )
        }
    }

    private func writeSwitchFiles(in rootURL: URL, plan: [PlannedMutant]) throws {
        var modules: Set<String> = []
        for mutant in plan {
            let parts = mutant.path.split(separator: "/")
            if parts.count >= 2 && parts[0] == "Sources" {
                modules.insert(String(parts[1]))
            }
        }
        for module in modules.sorted() {
            let switchURL = rootURL
                .appending(path: "Sources")
                .appending(path: module)
                .appending(path: MutantPlanner.switchFileName)
            do {
                try MutantRewriter.switchFileContent.write(to: switchURL, atomically: true, encoding: .utf8)
            } catch {
                throw MutateToolError(
                    publicMessage: "Could not write the mutant switch file.",
                    detailMessage: "Failed to write \(switchURL.path(percentEncoded: false)): \(error)"
                )
            }
        }
    }

    private func appendLog(_ text: String, to logURL: URL?) {
        guard let logURL else { return }
        let path = logURL.path(percentEncoded: false)
        if !FileManager.default.fileExists(atPath: path) {
            _ = FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
