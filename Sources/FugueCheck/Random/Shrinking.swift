public struct PropertyFailure<Input: Sendable>: Error, Sendable {
    public let seed: UInt64
    /// The shortest input found that still fails.
    public let input: Input
    /// True when shrinking stopped at its step limit.
    public let reachedShrinkLimit: Bool
    /// Names the seed and the input as a Swift literal (`String(reflecting:)`), and contains
    /// "not fully shrunk" when the step limit was reached.
    public let message: String

    public init(seed: UInt64, input: Input, reachedShrinkLimit: Bool, message: String) {
        self.seed = seed
        self.input = input
        self.reachedShrinkLimit = reachedShrinkLimit
        self.message = message
    }
}

/// Run `holds` on one input per seed. Returns nil when it held for all of them, otherwise the first
/// failure, shrunk. `shrink` lists smaller versions of an input, the smallest first.
public func firstFailure<Input: Sendable>(
    seeds: [UInt64],
    shrinkSteps: Int = GeneratorLimits.standard.shrinkSteps,
    generate: (inout SeededGenerator) -> Input,
    shrink: (Input) -> [Input],
    holds: (Input) throws -> Bool
) -> PropertyFailure<Input>? {
    func fails(_ value: Input) -> Bool {
        do {
            return !(try holds(value))
        } catch {
            return true
        }
    }

    let stepLimit = max(0, shrinkSteps)

    for seed in seeds {
        var generator = SeededGenerator(seed: seed)
        let initial = generate(&generator)
        guard fails(initial) else { continue }

        var current = initial
        var steps = 0

        while steps < stepLimit {
            var shrank = false
            for candidate in shrink(current) {
                if fails(candidate) {
                    current = candidate
                    steps += 1
                    shrank = true
                    break
                }
            }
            if !shrank {
                break
            }
        }

        let reachedLimit = steps >= stepLimit && !shrink(current).isEmpty
        var message = "Seed \(seed) failed with input \(String(reflecting: current))"
        if reachedLimit {
            message += " (not fully shrunk: reached \(stepLimit)-step limit)"
        }
        return PropertyFailure(
            seed: seed,
            input: current,
            reachedShrinkLimit: reachedLimit,
            message: message
        )
    }

    return nil
}

/// Lists smaller versions of `text`, smallest first.
public func shrunkTexts(_ text: String) -> [String] {
    let characters = Array(text)
    let count = characters.count
    guard count > 0 else { return [] }
    if count == 1 { return [""] }

    var candidates: [String] = []
    var seen: Set<String> = [text]

    func append(_ value: String) {
        if seen.insert(value).inserted {
            candidates.append(value)
        }
    }

    append("")

    let midpoint = count / 2
    append(String(characters[0..<midpoint]))
    append(String(characters[midpoint..<count]))

    var chunks = 4
    while chunks <= 64 && chunks < count {
        let size = max(1, count / chunks)
        var start = 0
        while start < count {
            let end = min(count, start + size)
            var reduced = Array(characters[0..<start])
            reduced.append(contentsOf: characters[end..<count])
            append(String(reduced))
            start = end
        }
        chunks *= 2
    }

    if count <= 64 {
        for index in 0..<count {
            var reduced = Array(characters[0..<index])
            reduced.append(contentsOf: characters[(index + 1)..<count])
            append(String(reduced))
        }
    } else {
        append(String(characters[1..<count]))
        append(String(characters[0..<(count - 1)]))
    }

    return candidates
}

/// Leaves out steps, then shortens the text of the ones that stay.
public func shrunkEdits(_ edits: [AbstractEdit]) -> [[AbstractEdit]] {
    let count = edits.count
    guard count > 0 else { return [] }

    var candidates: [[AbstractEdit]] = []
    var seen: Set<[AbstractEdit]> = [edits]

    func append(_ value: [AbstractEdit]) {
        if seen.insert(value).inserted {
            candidates.append(value)
        }
    }

    append([])

    if count >= 2 {
        let midpoint = count / 2
        append(Array(edits[0..<midpoint]))
        append(Array(edits[midpoint..<count]))
    }

    var chunks = 4
    while chunks <= 64 && chunks < count {
        let size = max(1, count / chunks)
        var start = 0
        while start < count {
            let end = min(count, start + size)
            var reduced = Array(edits[0..<start])
            reduced.append(contentsOf: edits[end..<count])
            append(reduced)
            start = end
        }
        chunks *= 2
    }

    for index in 0..<count {
        var reduced = edits
        reduced.remove(at: index)
        append(reduced)
    }

    for index in 0..<count {
        guard case .replace(let ranges, let text, let author, let undoneBy) = edits[index] else {
            continue
        }
        if ranges.count > 1 {
            for rangeIndex in 0..<ranges.count {
                var smallerRanges = ranges
                smallerRanges.remove(at: rangeIndex)
                var updated = edits
                updated[index] = .replace(smallerRanges, with: text, author: author, undoneBy: undoneBy)
                append(updated)
            }
        }
        for shorter in shrunkTexts(text) {
            var updated = edits
            updated[index] = .replace(ranges, with: shorter, author: author, undoneBy: undoneBy)
            append(updated)
        }
    }

    return candidates
}
