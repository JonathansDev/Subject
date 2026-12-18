import Testing

/// "FugueText rule 3 failed" or "FugueText rules 3, 4 failed" from a test name such as
/// `fugueTextR3R4RoundTrip`; nil when the name carries no rule.
public func ruleLine(testName: String) -> String? {
    let baseName = testName.prefix { $0 != "(" }
    let characters = Array(baseName)
    guard let first = characters.first, first.isASCII, first.isLowercase else { return nil }

    var boundary: Int?
    var index = 1
    while index + 1 < characters.count {
        if characters[index] == "R", isASCIIDigit(characters[index + 1]) {
            boundary = index
            break
        }
        index += 1
    }
    guard let ruleStart = boundary else { return nil }

    var numbers: [Int] = []
    index = ruleStart
    while index + 1 < characters.count, characters[index] == "R", isASCIIDigit(characters[index + 1]) {
        index += 1
        var digits = ""
        while index < characters.count, isASCIIDigit(characters[index]) {
            digits.append(characters[index])
            index += 1
        }
        guard let number = Int(digits) else { return nil }
        numbers.append(number)
    }

    guard !numbers.isEmpty, index < characters.count, characters[index].isASCII, characters[index].isUppercase else {
        return nil
    }

    let spec = first.uppercased() + String(characters[1..<ruleStart])
    if numbers.count == 1 {
        return "\(spec) rule \(numbers[0]) failed"
    }
    let joined = numbers.map(String.init).joined(separator: ", ")
    return "\(spec) rules \(joined) failed"
}

/// Runs a check that is known to fail now and then. A failure inside, whether a thrown error or a
/// failed `#expect`, does not turn CI red, and neither does a run where the check passes. The log gets
/// one line: "Known issue: <todo> <reason>".
public func knownIssue(_ todo: String, _ reason: String, _ body: () throws -> Void) {
    print("Known issue: \(todo) \(reason)")
    withKnownIssue(Comment(rawValue: "\(todo) \(reason)"), isIntermittent: true) {
        try body()
    }
}

private func isASCIIDigit(_ character: Character) -> Bool {
    character.isASCII && character.isNumber
}
