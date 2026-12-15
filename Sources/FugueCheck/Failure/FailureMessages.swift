/// "FugueText rule 3 failed" or "FugueText rules 3, 4 failed" from a test name such as
/// `fugueTextR3R4RoundTrip`; nil when the name carries no rule.
public func ruleLine(testName: String) -> String? { fatalError("Unimplemented") }

/// Runs a check that is known to fail now and then. A failure inside does not turn CI red, and the
/// log gets one line: "Known issue: <todo> <reason>".
public func knownIssue(_ todo: String, _ reason: String, _ body: () throws -> Void) { fatalError("Unimplemented") }
