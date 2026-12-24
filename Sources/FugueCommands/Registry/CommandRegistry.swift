@MainActor
public final class CommandRegistry {
    var commands: [String: Command] = [:]
    var retired: [String: String] = [:]
    var recentCommands: [String] = []

    /// The language of every index made from now on; English at first. The app sets it when it starts and
    /// again when the user picks another one. Messages in outcomes are read with `CommandText.text(in:)`.
    public var language: CommandLanguage = .english

    public init() {}

    /// For apps and extensions, whose owner name may not begin with "Fugue".
    public func register(_ command: Command, owner: String) throws(RegistrationError) {
        try insert(command, expectedOwner: owner, allowReservedOwner: false)
    }

    /// For Fugue's own modules.
    package func registerBuiltIn(_ command: Command, module: String) throws(RegistrationError) {
        try insert(command, expectedOwner: module, allowReservedOwner: true)
    }

    public func unregister(_ name: String) {
        if commands.removeValue(forKey: name) != nil {
            retired = retired.filter { $0.value != name }
        } else {
            retired.removeValue(forKey: name)
        }
    }

    /// Keep `oldName` working as another name for `newName`, marked as retired in the complete list.
    public func retire(_ oldName: String, replacedBy newName: String) throws(RegistrationError) {
        guard CommandName(oldName) != nil else {
            throw .invalidName(oldName)
        }
        guard commands[newName] != nil else {
            throw .unknownReplacement(newName)
        }
        guard commands[oldName] == nil, retired[oldName] == nil else {
            throw .duplicateName(oldName)
        }
        retired[oldName] = newName
    }

    /// Every command, retired names included, in order of name.
    public var allCommands: [CommandListing] {
        var listings: [CommandListing] = []
        listings.reserveCapacity(commands.count + retired.count)
        for command in commands.values {
            listings.append(
                CommandListing(
                    name: command.name,
                    title: command.title,
                    summary: command.summary,
                    parameters: command.parameters,
                    agentsMayRun: command.agentsMayRun,
                    replacedBy: nil
                )
            )
        }
        for (oldName, newName) in retired {
            guard let target = commands[newName] else { continue }
            listings.append(
                CommandListing(
                    name: oldName,
                    title: target.title,
                    summary: target.summary,
                    parameters: target.parameters,
                    agentsMayRun: target.agentsMayRun,
                    replacedBy: newName
                )
            )
        }
        listings.sort { $0.name < $1.name }
        return listings
    }

    public func index(context: any CommandContext) -> CommandIndex {
        let currentLanguage = language
        var recentRanks: [String: Int] = [:]
        recentRanks.reserveCapacity(recentCommands.count)
        for (rank, name) in recentCommands.enumerated() {
            let canonical = retired[name] ?? name
            if recentRanks[canonical] == nil {
                recentRanks[canonical] = rank
            }
        }
        var entries: [CommandIndex.Entry] = []
        entries.reserveCapacity(commands.count)
        for command in commands.values {
            let reason = command.unavailableReason(context)?.text(in: currentLanguage)
            entries.append(
                CommandIndex.Entry(
                    name: command.name,
                    englishTitle: command.title.english,
                    displayTitle: command.title.text(in: currentLanguage),
                    unavailableReason: reason,
                    recentRank: recentRanks[command.name]
                )
            )
        }
        return CommandIndex(entries: entries)
    }

    /// Names the user ran and completed, the latest first. Held in memory only.
    public func exportRecentCommands() -> [String] {
        recentCommands
    }

    public func importRecentCommands(_ names: [String]) {
        var seen: Set<String> = []
        seen.reserveCapacity(names.count)
        recentCommands = names.filter { seen.insert($0).inserted }
    }

    func recordUserCompletion(of name: String) {
        if let existing = recentCommands.firstIndex(of: name) {
            recentCommands.remove(at: existing)
        }
        recentCommands.insert(name, at: 0)
    }

    private func insert(_ command: Command, expectedOwner: String, allowReservedOwner: Bool) throws(RegistrationError) {
        guard let parsed = CommandName(command.name) else {
            throw .invalidName(command.name)
        }
        if !allowReservedOwner, expectedOwner.hasPrefix("Fugue") {
            throw .reservedOwner(expectedOwner)
        }
        guard parsed.owner == expectedOwner else {
            throw .wrongOwner(command.name)
        }
        guard commands[command.name] == nil, retired[command.name] == nil else {
            throw .duplicateName(command.name)
        }
        commands[command.name] = command
    }
}
