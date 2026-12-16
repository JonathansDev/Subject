public enum ParameterType: Hashable, Sendable {
    case text
    case integer
    case boolean
    case choice([String])
    case position
    case range

    func matches(_ value: ParameterValue) -> Bool {
        switch (self, value) {
        case (.text, .text), (.integer, .integer), (.boolean, .boolean), (.position, .position), (.range, .range):
            true
        case (.choice(let allowed), .choice(let selected)):
            allowed.contains(selected)
        default:
            false
        }
    }
}

/// Positions and ranges count characters (graphemes).
public enum ParameterValue: Hashable, Sendable {
    case text(String)
    case integer(Int)
    case boolean(Bool)
    case choice(String)
    case position(Int)
    case range(Range<Int>)
}

public enum ParameterNeed: Hashable, Sendable {
    case required
    /// Left out, the command gets this value.
    case optional(default: ParameterValue)
    /// Left out, the command gets nothing and uses what the parameter's summary says, such as the
    /// selection or the whole document. With `agentsMustGive`, an agent that leaves it out gets
    /// `badParameter`.
    case fromContext(agentsMustGive: Bool)
}

public struct CommandParameter: Hashable, Sendable {
    public let name: String
    public let type: ParameterType
    public let summary: CommandText
    public let need: ParameterNeed

    public init(name: String, type: ParameterType, summary: CommandText, need: ParameterNeed) {
        self.name = name
        self.type = type
        self.summary = summary
        self.need = need
    }
}
