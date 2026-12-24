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
    public func text(in language: CommandLanguage) -> String {
        if !translations.isEmpty {
            let normalized =
                language.code.contains("_")
                ? String(language.code.map { $0 == "_" ? "-" : $0 })
                : language.code
            if let exact = translations[normalized], !exact.isEmpty {
                return exact
            }
            if normalized != language.code, let raw = translations[language.code], !raw.isEmpty {
                return raw
            }
            var candidate = normalized
            while let dash = candidate.lastIndex(of: "-") {
                let dropped = candidate[candidate.index(after: dash)...]
                candidate = String(candidate[..<dash])
                // Do not cross script subtags such as zh-Hant -> zh or zh-Hans -> zh.
                if dropped.count == 4 { break }
                if let fallback = translations[candidate], !fallback.isEmpty {
                    return fallback
                }
            }
        }
        if let fromTable = language.table[english], !fromTable.isEmpty {
            return fromTable
        }
        return english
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
    /// Whether `CommandRegistry.run` delegates availability checks to `run` instead of calling
    /// `unavailableReason` up front (default `false`; built-in commands whose availability depends
    /// on the caller or explicit arguments check availability inside `run` while `unavailableReason`
    /// still populates the command palette listing).
    package let delegatesAvailabilityToRun: Bool

    public init(
        name: String,
        title: CommandText,
        summary: CommandText,
        parameters: [CommandParameter] = [],
        agentsMayRun: Bool = false,
        unavailableReason: @escaping @MainActor @Sendable (any CommandContext) -> CommandText? = { _ in nil },
        run: @escaping @MainActor @Sendable (CommandCall, any CommandContext) async throws -> CommandOutcome
    ) {
        self.init(
            name: name,
            title: title,
            summary: summary,
            parameters: parameters,
            agentsMayRun: agentsMayRun,
            delegatesAvailabilityToRun: false,
            unavailableReason: unavailableReason,
            run: run
        )
    }

    package init(
        name: String,
        title: CommandText,
        summary: CommandText,
        parameters: [CommandParameter] = [],
        agentsMayRun: Bool = false,
        delegatesAvailabilityToRun: Bool,
        unavailableReason: @escaping @MainActor @Sendable (any CommandContext) -> CommandText? = { _ in nil },
        run: @escaping @MainActor @Sendable (CommandCall, any CommandContext) async throws -> CommandOutcome
    ) {
        self.name = name
        self.title = title
        self.summary = summary
        self.parameters = parameters
        self.agentsMayRun = agentsMayRun
        self.delegatesAvailabilityToRun = delegatesAvailabilityToRun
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
