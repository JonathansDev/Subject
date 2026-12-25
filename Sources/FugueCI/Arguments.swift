/// The options of one subcommand: options that take a value (and may repeat), multi-value options
/// that consume values until the next option, options without one, and the loose arguments.
struct Arguments {
    private var values: [String: [String]] = [:]
    private(set) var flags: Set<String> = []
    private(set) var positionals: [String] = []

    init(
        _ arguments: [String],
        valued: Set<String>,
        multiValued: Set<String> = [],
        flagged: Set<String> = []
    ) throws {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if flagged.contains(argument) {
                flags.insert(argument)
            } else if multiValued.contains(argument) {
                var consumed = 0
                while index < arguments.count && !arguments[index].hasPrefix("--") {
                    values[argument, default: []].append(arguments[index])
                    index += 1
                    consumed += 1
                }
                guard consumed > 0 else { throw ToolError("\(argument) needs a value") }
            } else if valued.contains(argument) {
                guard index < arguments.count else { throw ToolError("\(argument) needs a value") }
                values[argument, default: []].append(arguments[index])
                index += 1
            } else if argument.hasPrefix("--") {
                throw ToolError("unknown option \(argument)")
            } else {
                positionals.append(argument)
            }
        }
    }

    /// The value of an option that must appear exactly once.
    func one(_ name: String) throws -> String {
        guard let found = values[name], let first = found.first else { throw ToolError("\(name) is missing") }
        guard found.count == 1 else { throw ToolError("\(name) is given more than once") }
        return first
    }

    /// The value of an option that may appear at most once.
    func optional(_ name: String) throws -> String? {
        guard let found = values[name], !found.isEmpty else { return nil }
        guard found.count == 1, let first = found.first else { throw ToolError("\(name) is given more than once") }
        return first
    }

    func all(_ name: String) -> [String] {
        values[name] ?? []
    }

    /// The values of a repeatable option that must supply at least one value.
    func atLeastOne(_ name: String) throws -> [String] {
        let found = all(name)
        guard !found.isEmpty else { throw ToolError("\(name) is missing") }
        return found
    }

    /// A required non-negative integer option.
    func wholeNumber(_ name: String) throws -> Int {
        let raw = try one(name)
        guard !raw.isEmpty,
            raw.allSatisfy({ $0.isASCII && $0.isNumber }),
            let value = Int(raw), value >= 0
        else {
            throw ToolError("\(name) is a whole number")
        }
        return value
    }

    /// An optional non-negative 64-bit unsigned integer option.
    func optionalUnsigned(_ name: String) throws -> UInt64? {
        guard let raw = try optional(name) else { return nil }
        guard !raw.isEmpty,
            raw.allSatisfy({ $0.isASCII && $0.isNumber }),
            let value = UInt64(raw)
        else {
            throw ToolError("\(name) is a non-negative integer")
        }
        return value
    }

    /// The one loose argument of a subcommand that takes a folder.
    func folder() throws -> String {
        guard positionals.count == 1, let first = positionals.first else { throw ToolError("give exactly one folder") }
        return first
    }
}
