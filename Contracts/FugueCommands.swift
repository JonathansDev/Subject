// What FugueCommands offers. Declarations only: the rule tests compile against this file, and the
// module must offer the same names with the behaviour the comments and the spec describe.

private func contractOnly() -> Never { fatalError("This is a contract, not the module.") }

/// The language an app shows, with the table it brings for it. A table is keyed by the English sentence.
public struct CommandLanguage: Hashable, Sendable {
    public static var english: CommandLanguage { CommandLanguage("en") }

    /// Such as `zh-Hant`.
    public let code: String
    public let table: [String: String]

    public init(_ code: String, table: [String: String] = [:]) {
        self.code = code
        self.table = table
    }
}

/// A text in English. Fugue's own texts bring no translations; a developer's own commands may, keyed by
/// language code (`zh-Hant`).
public struct CommandText: Hashable, Sendable {
    public let english: String
    public let translations: [String: String]

    public init(_ english: String, translations: [String: String] = [:]) {
        self.english = english
        self.translations = translations
    }

    /// The text's own translation, else the one in the language's table, else English. A translation for
    /// `zh-Hant` also serves `zh-Hant-TW`. An empty translation counts as missing.
    public func text(in language: CommandLanguage) -> String { contractOnly() }
}

public enum ParameterType: Hashable, Sendable {
    case text
    case integer
    case boolean
    case choice([String])
    case position
    case range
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
    /// selection or the whole document.
    case fromContext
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

/// Who runs a command, as the host app declares it.
public enum CommandCaller: Hashable, Sendable {
    case user
    case agent(String)
}

/// A message for people and the values behind it, such as how many places were replaced.
public struct CommandReport: Hashable, Sendable {
    public let message: CommandText
    public let details: [String: ParameterValue]

    public init(_ message: CommandText, details: [String: ParameterValue] = [:]) {
        self.message = message
        self.details = details
    }
}

public enum CommandOutcome: Hashable, Sendable {
    case completed(CommandReport?)
    /// The change waits for the user to accept it. The details name what waits; running again only adds another.
    case waiting(CommandReport)
    case unavailable(CommandReport)
    case callerNotAllowed
    /// A required parameter is missing, or one has the wrong type or an unlisted choice.
    case badParameter(String)
    case failed(CommandReport)
    case unknownCommand
}

/// What a command works on. The registering module defines the type; FugueCommands only passes it on.
@MainActor
public protocol CommandContext: AnyObject {}

public struct CommandCall: Sendable {
    public let caller: CommandCaller
    /// Defaults are already filled in.
    public let arguments: [String: ParameterValue]

    public init(caller: CommandCaller, arguments: [String: ParameterValue]) {
        self.caller = caller
        self.arguments = arguments
    }
}

public struct Command: Sendable {
    /// "Owner.action", such as `MDView.openNote`.
    public let name: String
    public let title: CommandText
    public let summary: CommandText
    public let parameters: [CommandParameter]
    public let agentsMayRun: Bool
    /// Nil when the command can run now, otherwise why not.
    public let unavailableReason: @MainActor @Sendable (any CommandContext) -> CommandText?
    /// An error thrown here becomes `failed`, with the error's own description as the message, or
    /// "Command failed." when it has none.
    public let run: @MainActor @Sendable (CommandCall, any CommandContext) async throws -> CommandOutcome

    public init(
        name: String,
        title: CommandText,
        summary: CommandText,
        parameters: [CommandParameter] = [],
        agentsMayRun: Bool = false,
        unavailableReason: @escaping @MainActor @Sendable (any CommandContext) -> CommandText? = { _ in nil },
        run: @escaping @MainActor @Sendable (CommandCall, any CommandContext) async throws -> CommandOutcome
    ) {
        self.name = name
        self.title = title
        self.summary = summary
        self.parameters = parameters
        self.agentsMayRun = agentsMayRun
        self.unavailableReason = unavailableReason
        self.run = run
    }
}

public enum RegistrationError: Error, Hashable, Sendable {
    /// Not "Owner.action" with a capitalised-as-written owner and a lowerCamelCase action.
    case invalidName(String)
    case duplicateName(String)
    /// The owner in the name is not the one registering.
    case wrongOwner(String)
    /// Only Fugue's own modules may use an owner that begins with "Fugue".
    case reservedOwner(String)
    /// A retired name must point to a registered command.
    case unknownReplacement(String)
}

/// One row of the complete list.
public struct CommandListing: Hashable, Sendable {
    public let name: String
    public let title: CommandText
    public let summary: CommandText
    public let parameters: [CommandParameter]
    public let agentsMayRun: Bool
    /// The new name when this one is retired, otherwise nil.
    public let replacedBy: String?

    public init(
        name: String, title: CommandText, summary: CommandText, parameters: [CommandParameter],
        agentsMayRun: Bool, replacedBy: String?
    ) {
        self.name = name
        self.title = title
        self.summary = summary
        self.parameters = parameters
        self.agentsMayRun = agentsMayRun
        self.replacedBy = replacedBy
    }
}

/// The five levels, best first.
public enum MatchLevel: Int, Hashable, Sendable, CaseIterable {
    case exact, prefix, acronym, substring, subsequence
}

public struct CommandMatch: Hashable, Sendable {
    public let name: String
    /// In the language the registry had when the index was made.
    public let title: String
    /// Nil for an empty query, which lists every command.
    public let level: MatchLevel?
    /// Why the command cannot run now, in the same language; nil when it can.
    public let unavailableReason: String?

    public init(name: String, title: String, level: MatchLevel?, unavailableReason: String?) {
        self.name = name
        self.title = title
        self.level = level
        self.unavailableReason = unavailableReason
    }
}

/// A snapshot of the registry that can be searched off the main actor. Retired names are not in it.
public struct CommandIndex: Sendable {
    public func search(_ query: String) -> [CommandMatch] { contractOnly() }
}

@MainActor
public final class CommandRegistry {
    public init() {}

    /// The language of every index made from now on; English at first. The app sets it when it starts and
    /// again when the user picks another one. Messages in outcomes are read with `CommandText.text(in:)`.
    public var language: CommandLanguage {
        get { contractOnly() }
        set { contractOnly() }
    }

    /// For apps and extensions, whose owner name may not begin with "Fugue".
    public func register(_ command: Command, owner: String) throws(RegistrationError) { contractOnly() }
    /// For Fugue's own modules.
    package func registerBuiltIn(_ command: Command, module: String) throws(RegistrationError) { contractOnly() }
    public func unregister(_ name: String) { contractOnly() }
    /// Keep `oldName` working as another name for `newName`, marked as retired in the complete list.
    public func retire(_ oldName: String, replacedBy newName: String) throws(RegistrationError) { contractOnly() }

    /// Every command, retired names included, in order of name.
    public var allCommands: [CommandListing] { contractOnly() }
    public func index(context: any CommandContext) -> CommandIndex { contractOnly() }

    public func run(
        _ name: String, arguments: [String: ParameterValue] = [:], caller: CommandCaller, context: any CommandContext
    ) async -> CommandOutcome { contractOnly() }

    /// Names the user ran and completed, the latest first. Held in memory only.
    public func exportRecentCommands() -> [String] { contractOnly() }
    public func importRecentCommands(_ names: [String]) { contractOnly() }
}
