/// A text in English and any other languages, keyed by language code (`zh-Hant`).
public struct CommandText: Hashable, Sendable {
    public let english: String
    public let translations: [String: String]

    public init(_ english: String, translations: [String: String] = [:]) {
        self.english = english
        self.translations = translations
    }

    /// The translation, or English when that language has none.
    public func text(in language: String) -> String {
        if let exact = translations[language], !exact.isEmpty {
            return exact
        }
        if language == "en" || language.hasPrefix("en-") {
            return english
        }
        if language.hasPrefix("zh-Hant-"), let fallback = translations["zh-Hant"], !fallback.isEmpty {
            return fallback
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
    /// An error thrown here becomes `failed`.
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
