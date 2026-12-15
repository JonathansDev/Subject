/// The options of one subcommand: options that take a value (and may repeat), options without one,
/// and the loose arguments.
struct Arguments {
    private var values: [String: [String]] = [:]
    private(set) var flags: Set<String> = []
    private(set) var positionals: [String] = []

    init(_ arguments: [String], valued: Set<String>, flagged: Set<String> = []) throws {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if flagged.contains(argument) {
                flags.insert(argument)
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

    func all(_ name: String) -> [String] {
        values[name] ?? []
    }

    /// The one loose argument of a subcommand that takes a folder.
    func folder() throws -> String {
        guard positionals.count == 1, let first = positionals.first else { throw ToolError("give exactly one folder") }
        return first
    }
}
