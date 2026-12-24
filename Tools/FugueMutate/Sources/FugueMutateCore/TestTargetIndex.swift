import Foundation
import SwiftParser
import SwiftSyntax

/// Indexes the Swift files in `Tests/<Module>Tests/` to compute incremental cache keys:
/// maps each test identifier to the file(s) declaring it and tracks all helper files that
/// hold no `@Test` declarations.
public struct TestTargetIndex: Sendable {
    public let fileContents: [String: String]
    public let helperFiles: [String]
    private let filesByQualifiedTest: [String: Set<String>]
    private let filesByFunctionName: [String: Set<String>]

    public init(
        fileContents: [String: String],
        helperFiles: [String],
        filesByQualifiedTest: [String: Set<String>],
        filesByFunctionName: [String: Set<String>]
    ) {
        self.fileContents = fileContents
        self.helperFiles = helperFiles
        self.filesByQualifiedTest = filesByQualifiedTest
        self.filesByFunctionName = filesByFunctionName
    }

    public static func load(root: String, module: String) throws -> TestTargetIndex {
        let rootURL = URL(filePath: root).standardizedFileURL
        let testsURL = rootURL.appending(path: "Tests").appending(path: "\(module)Tests")
        let values = try? testsURL.resourceValues(forKeys: [.isDirectoryKey])
        guard values?.isDirectory == true else {
            return TestTargetIndex(
                fileContents: [:],
                helperFiles: [],
                filesByQualifiedTest: [:],
                filesByFunctionName: [:]
            )
        }

        guard let enumerator = FileManager.default.enumerator(
            at: testsURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw MutateToolError(
                publicMessage: "Could not read the test target folder.",
                detailMessage: "FileManager.enumerator failed for \(testsURL.path(percentEncoded: false))"
            )
        }

        let rootPath = rootURL.path(percentEncoded: false)
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var relativePaths: [String] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "swift" else { continue }
            let standardized = fileURL.standardizedFileURL.path(percentEncoded: false)
            guard standardized.hasPrefix(rootPrefix) else { continue }
            relativePaths.append(String(standardized.dropFirst(rootPrefix.count)))
        }
        relativePaths.sort()

        var contents: [String: String] = [:]
        var helperFiles: [String] = []
        var byQualified: [String: Set<String>] = [:]
        var byFunction: [String: Set<String>] = [:]

        for relativePath in relativePaths {
            let fileURL = rootURL.appending(path: relativePath)
            let text: String
            do {
                text = try String(contentsOf: fileURL, encoding: .utf8)
            } catch {
                throw MutateToolError(
                    publicMessage: "Could not read a test source file.",
                    detailMessage: "Failed to read \(relativePath): \(error)"
                )
            }
            contents[relativePath] = text
            let found = findDeclaredTests(in: text)
            if found.isEmpty {
                helperFiles.append(relativePath)
            } else {
                for entry in found {
                    byFunction[entry.functionName, default: []].insert(relativePath)
                    if !entry.suitePath.isEmpty {
                        byQualified["\(entry.suitePath)/\(entry.functionName)", default: []].insert(relativePath)
                    }
                }
            }
        }

        return TestTargetIndex(
            fileContents: contents,
            helperFiles: helperFiles.sorted(),
            filesByQualifiedTest: byQualified,
            filesByFunctionName: byFunction
        )
    }

    public func relevantFiles(for testIDs: [String]) -> [String] {
        var selected = Set(helperFiles)
        for testID in testIDs {
            let funcName = TestOutputParser.testFunctionName(from: testID)
            if let suite = TestOutputParser.testSuiteName(from: testID),
                let qualifiedMatches = filesByQualifiedTest["\(suite)/\(funcName)"],
                !qualifiedMatches.isEmpty
            {
                selected.formUnion(qualifiedMatches)
            } else if let nameMatches = filesByFunctionName[funcName] {
                selected.formUnion(nameMatches)
            }
        }
        return selected.sorted()
    }

    public func cacheKey(functionText: String, testIDs: [String]) -> String {
        var payload = functionText
        payload.append("\0")
        for path in relevantFiles(for: testIDs) {
            payload.append(path)
            payload.append("\0")
            payload.append(fileContents[path] ?? "")
            payload.append("\0")
        }
        return Hashing.sha256Hex(payload)
    }

    private struct DeclaredTest {
        let suitePath: String
        let functionName: String
    }

    private static func findDeclaredTests(in source: String) -> [DeclaredTest] {
        let tree = Parser.parse(source: source)
        let collector = TestDeclCollector(viewMode: .sourceAccurate)
        collector.walk(tree)
        return collector.found
    }

    private final class TestDeclCollector: SyntaxVisitor {
        private var typeStack: [String] = []
        var found: [DeclaredTest] = []

        private static func hasTestAttribute(_ attributes: AttributeListSyntax) -> Bool {
            for element in attributes {
                if case .attribute(let attr) = element {
                    let name = attr.attributeName.trimmedDescription
                    if name == "Test" || name == "Testing.Test" {
                        return true
                    }
                }
            }
            return false
        }

        override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
            typeStack.append(node.name.text)
            return .visitChildren
        }
        override func visitPost(_ node: StructDeclSyntax) { typeStack.removeLast() }

        override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
            typeStack.append(node.name.text)
            return .visitChildren
        }
        override func visitPost(_ node: ClassDeclSyntax) { typeStack.removeLast() }

        override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
            typeStack.append(node.name.text)
            return .visitChildren
        }
        override func visitPost(_ node: EnumDeclSyntax) { typeStack.removeLast() }

        override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
            typeStack.append(node.name.text)
            return .visitChildren
        }
        override func visitPost(_ node: ActorDeclSyntax) { typeStack.removeLast() }

        override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
            typeStack.append(MutantFinder.strippedStatement(node.extendedType))
            return .visitChildren
        }
        override func visitPost(_ node: ExtensionDeclSyntax) { typeStack.removeLast() }

        override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
            if Self.hasTestAttribute(node.attributes) {
                found.append(
                    DeclaredTest(
                        suitePath: typeStack.joined(separator: "."),
                        functionName: node.name.text
                    )
                )
            }
            return .skipChildren
        }
    }
}
