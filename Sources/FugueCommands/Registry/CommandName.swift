/// Parsed `Owner.action` identifier for a command.
struct CommandName: Hashable, Sendable {
    let owner: String
    let action: String

    init?(_ raw: String) {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let ownerPart = parts[0]
        let actionPart = parts[1]
        guard Self.isValidOwner(ownerPart), Self.isValidAction(actionPart) else { return nil }
        self.owner = String(ownerPart)
        self.action = String(actionPart)
    }

    private static func isValidOwner(_ part: Substring) -> Bool {
        guard let first = part.first, isASCIILetter(first) else { return false }
        return part.allSatisfy(isASCIIAlphanumeric)
    }

    private static func isValidAction(_ part: Substring) -> Bool {
        guard let first = part.first, isASCIILowercase(first) else { return false }
        return part.allSatisfy(isASCIIAlphanumeric)
    }

    private static func isASCIILowercase(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return value >= 0x61 && value <= 0x7A
    }

    private static func isASCIILetter(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return (value >= 0x41 && value <= 0x5A) || (value >= 0x61 && value <= 0x7A)
    }

    private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return (value >= 0x30 && value <= 0x39)
            || (value >= 0x41 && value <= 0x5A)
            || (value >= 0x61 && value <= 0x7A)
    }
}
