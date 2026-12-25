import Foundation

/// Discovers Swift files in `Sources/<Module>/` (excluding `Platform/` and the generated switch file)
/// and plans all mutants in deterministic `(path, line, column)` order.
public enum MutantPlanner {
    public static let switchFileName = "__FugueMutantSwitch.swift"

    public static func sourceFiles(root: String, module: String) throws -> [String] {
        let rootURL = URL(filePath: root).standardizedFileURL
        let moduleURL = rootURL.appending(path: "Sources").appending(path: module)
        let resourceValues = try? moduleURL.resourceValues(forKeys: [.isDirectoryKey])
        guard resourceValues?.isDirectory == true else {
            throw MutateToolError(
                publicMessage: "The module sources folder does not exist.",
                detailMessage: "Missing module sources folder at \(moduleURL.path(percentEncoded: false))"
            )
        }

        guard let enumerator = FileManager.default.enumerator(
            at: moduleURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw MutateToolError(
                publicMessage: "Could not read the module sources folder.",
                detailMessage: "FileManager.enumerator failed for \(moduleURL.path(percentEncoded: false))"
            )
        }

        let rootPath = rootURL.path(percentEncoded: false)
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var relativePaths: [String] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "swift" else { continue }
            guard fileURL.lastPathComponent != switchFileName else { continue }
            let standardized = fileURL.standardizedFileURL.path(percentEncoded: false)
            guard standardized.hasPrefix(rootPrefix) else { continue }
            let relative = String(standardized.dropFirst(rootPrefix.count))
            guard !MutantFinder.isInPlatformFolder(relative) else { continue }
            relativePaths.append(relative)
        }
        return relativePaths.sorted()
    }

    public static func plan(root: String, module: String) throws -> [PlannedMutant] {
        let files = try sourceFiles(root: root, module: module)
        let rootURL = URL(filePath: root).standardizedFileURL
        var all: [PlannedMutant] = []
        var nextNumber = 1
        for relativePath in files {
            let fileURL = rootURL.appending(path: relativePath)
            let source: String
            do {
                source = try String(contentsOf: fileURL, encoding: .utf8)
            } catch {
                throw MutateToolError(
                    publicMessage: "Could not read a source file.",
                    detailMessage: "Failed to read \(relativePath): \(error)"
                )
            }
            let fileMutants = MutantFinder.findMutants(
                in: source,
                path: relativePath,
                startingNumber: nextNumber
            )
            all.append(contentsOf: fileMutants)
            nextNumber += fileMutants.count
        }
        return all
    }
}
