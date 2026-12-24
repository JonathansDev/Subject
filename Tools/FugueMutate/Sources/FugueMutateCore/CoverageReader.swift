import Foundation

/// Pure reader for `llvm-cov export` JSON. Maps each executed non-gap coverage region to the
/// 1-based source lines it spans within `Sources/<Module>/`.
public enum CoverageReader {
    private struct ExportDocument: Decodable {
        let data: [ExportData]
    }

    private struct ExportData: Decodable {
        let files: [ExportFile]
    }

    private struct ExportFile: Decodable {
        let filename: String
        let segments: [CoverageSegment]
    }

    private struct CoverageSegment: Decodable {
        let line: Int
        let column: Int
        let count: Int64
        let hasCount: Bool
        let isRegionEntry: Bool
        let isGapRegion: Bool

        init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            self.line = try container.decode(Int.self)
            self.column = try container.decode(Int.self)
            self.count = try container.decode(Int64.self)
            self.hasCount = try container.decode(Bool.self)
            self.isRegionEntry = try container.decode(Bool.self)
            if !container.isAtEnd {
                self.isGapRegion = try container.decode(Bool.self)
            } else {
                self.isGapRegion = false
            }
        }
    }

    public static func coveredLines(
        from jsonText: String,
        root: String,
        module: String
    ) throws -> [String: [Int]] {
        let document: ExportDocument
        do {
            document = try JSONDecoder().decode(ExportDocument.self, from: Data(jsonText.utf8))
        } catch {
            throw MutateToolError(
                publicMessage: "Could not read coverage data.",
                detailMessage: "Failed to decode llvm-cov export JSON: \(error)"
            )
        }

        let normalizedRoot = URL(filePath: root).standardizedFileURL
            .resolvingSymlinksInPath()
            .path(percentEncoded: false)
        let rawRoot = URL(filePath: root).standardizedFileURL.path(percentEncoded: false)
        let prefixes = Array(Set([
            normalizedRoot.hasSuffix("/") ? normalizedRoot : normalizedRoot + "/",
            rawRoot.hasSuffix("/") ? rawRoot : rawRoot + "/",
            "/private" + (rawRoot.hasSuffix("/") ? rawRoot : rawRoot + "/"),
        ]))
        let modulePrefix = "Sources/\(module)/"

        var result: [String: Set<Int>] = [:]
        for entry in document.data {
            for file in entry.files {
                guard let relative = relativeSourcePath(
                    file.filename,
                    prefixes: prefixes,
                    modulePrefix: modulePrefix
                ) else {
                    continue
                }
                guard !MutantFinder.isInPlatformFolder(relative),
                    !relative.hasSuffix("/\(MutantPlanner.switchFileName)")
                else {
                    continue
                }
                let lines = coveredLines(in: file.segments)
                if !lines.isEmpty {
                    result[relative, default: []].formUnion(lines)
                }
            }
        }
        return result.mapValues { $0.sorted() }
    }

    private static func coveredLines(in segments: [CoverageSegment]) -> Set<Int> {
        var covered: Set<Int> = []
        for index in segments.indices {
            let segment = segments[index]
            guard segment.hasCount, !segment.isGapRegion, segment.count > 0 else {
                continue
            }
            if index + 1 < segments.count {
                let next = segments[index + 1]
                if next.line == segment.line {
                    if next.column > segment.column || segment.isRegionEntry {
                        covered.insert(segment.line)
                    }
                } else if next.line > segment.line {
                    let endLine = next.column == 1 ? next.line - 1 : next.line
                    if endLine >= segment.line {
                        for line in segment.line...endLine {
                            covered.insert(line)
                        }
                    }
                }
            } else {
                covered.insert(segment.line)
            }
        }
        return covered
    }

    private static func relativeSourcePath(
        _ filename: String,
        prefixes: [String],
        modulePrefix: String
    ) -> String? {
        if filename.hasPrefix(modulePrefix) {
            return filename
        }
        for prefix in prefixes where filename.hasPrefix(prefix) {
            let candidate = String(filename.dropFirst(prefix.count))
            if candidate.hasPrefix(modulePrefix) {
                return candidate
            }
        }
        if let range = filename.range(of: "/" + modulePrefix) {
            return String(filename[filename.index(after: range.lowerBound)...])
        }
        return nil
    }
}
