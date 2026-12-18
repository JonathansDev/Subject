import Foundation

extension CommandRegistry {
    public func run(
        _ name: String,
        arguments: [String: ParameterValue] = [:],
        caller: CommandCaller,
        context: any CommandContext
    ) async -> CommandOutcome {
        let canonicalName: String
        let command: Command
        if let active = commands[name] {
            canonicalName = name
            command = active
        } else if let replacement = retired[name], let active = commands[replacement] {
            canonicalName = replacement
            command = active
        } else {
            return .unknownCommand
        }

        if case .agent = caller, !command.agentsMayRun {
            return .callerNotAllowed
        }

        let resolvedArguments: [String: ParameterValue]
        switch resolveArguments(arguments, for: command.parameters, caller: caller) {
        case .valid(let values):
            resolvedArguments = values
        case .invalid(let badName):
            return .badParameter(badName)
        }

        if arguments.isEmpty || command.checksAvailabilityWithArguments {
            if let reason = command.unavailableReason(context) {
                return .unavailable(CommandReport(reason))
            }
        }

        let call = CommandCall(caller: caller, arguments: resolvedArguments)
        let outcome: CommandOutcome
        do {
            outcome = try await command.run(call, context)
        } catch {
            return .failed(CommandReport(failureMessage(for: error)))
        }

        if case .completed = outcome, caller == .user {
            recordUserCompletion(of: canonicalName)
        }
        return outcome
    }

    private enum ArgumentResolution {
        case valid([String: ParameterValue])
        case invalid(String)
    }

    private func resolveArguments(
        _ arguments: [String: ParameterValue],
        for parameters: [CommandParameter],
        caller: CommandCaller
    ) -> ArgumentResolution {
        var resolved: [String: ParameterValue] = [:]
        resolved.reserveCapacity(parameters.count)

        for parameter in parameters {
            if let value = arguments[parameter.name] {
                guard parameter.type.matches(value) else {
                    return .invalid(parameter.name)
                }
                resolved[parameter.name] = value
                continue
            }

            switch parameter.need {
            case .required:
                return .invalid(parameter.name)
            case .optional(let defaultValue):
                guard parameter.type.matches(defaultValue) else {
                    return .invalid(parameter.name)
                }
                resolved[parameter.name] = defaultValue
            case .fromContext(let agentsMustGive):
                if agentsMustGive, case .agent = caller {
                    return .invalid(parameter.name)
                }
            }
        }

        for key in arguments.keys.sorted() where resolved[key] == nil {
            return .invalid(key)
        }

        return .valid(resolved)
    }

    private func failureMessage(for error: any Error) -> CommandText {
        if let localized = error as? any LocalizedError,
            let description = localized.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
            !description.isEmpty
        {
            let english = String(
                localized: "Command failed: \(description)",
                bundle: .module,
                locale: Locale(identifier: "en")
            )
            let traditionalChinese = String(
                localized: "Command failed: \(description)",
                bundle: .module,
                locale: Locale(identifier: "zh-Hant")
            )
            return CommandText(english, translations: ["zh-Hant": traditionalChinese])
        }

        let english = String(
            localized: "Command failed.",
            bundle: .module,
            locale: Locale(identifier: "en")
        )
        let traditionalChinese = String(
            localized: "Command failed.",
            bundle: .module,
            locale: Locale(identifier: "zh-Hant")
        )
        return CommandText(english, translations: ["zh-Hant": traditionalChinese])
    }
}
