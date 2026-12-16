/// The five levels, best first.
public enum MatchLevel: Int, Hashable, Sendable, CaseIterable {
    case exact, prefix, acronym, substring, subsequence
}

public struct CommandMatch: Hashable, Sendable {
    public let name: String
    /// In the index's language.
    public let title: String
    /// Nil for an empty query, which lists every command.
    public let level: MatchLevel?
    /// Why the command cannot run now, in the index's language; nil when it can.
    public let unavailableReason: String?

    public init(name: String, title: String, level: MatchLevel?, unavailableReason: String?) {
        self.name = name
        self.title = title
        self.level = level
        self.unavailableReason = unavailableReason
    }
}
