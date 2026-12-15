import Foundation

/// Finds `#available`, `@available` and `#if compiler` outside a module's `Platform/` folder, so code for
/// one system generation lives in one folder that can be deleted when that generation is dropped.
enum PlatformCommand {
    /// Written in pieces so that this file does not contain what it looks for.
    private static let markers = ["#" + "available", "@" + "available", "#" + "if compiler", "#" + "elseif compiler"]

    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Arguments(arguments, valued: [])
        let root = URL(filePath: try options.folder(), directoryHint: .isDirectory)
        var lines: [String] = []
        for file in try Files.list(under: root) where file.relativePath.hasSuffix(".swift") {
            let folders = file.relativePath.split(separator: "/").dropLast()
            if folders.contains("Platform") { continue }
            for (index, line) in Files.lines(of: try Files.text(of: file.url)).enumerated() {
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("//") { continue }
                if markers.contains(where: { text.contains($0) }) {
                    lines.append("\(file.relativePath):\(index + 1): \(text)")
                }
            }
        }
        return CommandResult(lines: lines, status: lines.isEmpty ? 0 : 1)
    }
}
