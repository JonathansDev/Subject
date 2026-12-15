import CryptoKit
import Foundation

struct SourceFile {
    /// Slash-separated, relative to the folder that was listed.
    let relativePath: String
    let url: URL
}

enum Files {
    /// Every regular file under `root`, sorted by path. Names that start with a dot are skipped, which
    /// leaves out `.build` and `.git`.
    static func list(under root: URL) throws -> [SourceFile] {
        var found: [SourceFile] = []
        try collect(root, prefix: "", into: &found)
        return found.sorted { $0.relativePath < $1.relativePath }
    }

    /// Like `list`, but a folder that does not exist holds nothing.
    static func listIfPresent(under root: URL) throws -> [SourceFile] {
        guard let values = try? root.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true else { return [] }
        return try list(under: root)
    }

    static func text(of url: URL) throws -> String {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ToolError("cannot read \(url.path(percentEncoded: false)): \(error.localizedDescription)")
        }
    }

    static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
    }

    /// Lines without their line ends; a CRLF counts as one end.
    static func lines(of text: String) -> [String] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    }

    private static func collect(_ folder: URL, prefix: String, into found: inout [SourceFile]) throws {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        } catch {
            throw ToolError("cannot list \(folder.path(percentEncoded: false)): \(error.localizedDescription)")
        }
        for entry in entries {
            let name = entry.lastPathComponent
            if try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false {
                try collect(entry, prefix: prefix + name + "/", into: &found)
            } else {
                found.append(SourceFile(relativePath: prefix + name, url: entry))
            }
        }
    }
}
