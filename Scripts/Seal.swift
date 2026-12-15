// Seals and opens one file with AES-256-GCM, for the public copies of this repository.
//
//   swift Scripts/Seal.swift seal <label> <input> <output>
//   swift Scripts/Seal.swift open <label> <input> <output>
//
// The key (32 random bytes in Base64) is read from standard input, because arguments and the
// environment are visible to other programs. The label is authenticated with the content, so a
// file sealed under one label does not open under another.

import CryptoKit
import Foundation

let header = Data("FUGUESEAL1\n".utf8)

enum SealFailure: Error, CustomStringConvertible {
    case usage
    case badKey
    case notSealed(String)
    case wrongKeyOrChanged(String)

    var description: String {
        switch self {
        case .usage: "usage: swift Scripts/Seal.swift seal|open <label> <input> <output>, key on standard input"
        case .badKey: "the key on standard input is not 32 bytes in Base64"
        case .notSealed(let path): "\(path) is not a sealed file"
        case .wrongKeyOrChanged(let path): "\(path) does not open: wrong key, wrong label or changed content"
        }
    }
}

func run(_ arguments: [String]) throws {
    guard arguments.count == 5 else { throw SealFailure.usage }
    let (action, label, input, output) = (arguments[1], arguments[2], arguments[3], arguments[4])
    guard let line = readLine(), let bytes = Data(base64Encoded: line), bytes.count == 32 else {
        throw SealFailure.badKey
    }
    let key = SymmetricKey(data: bytes)
    let authenticated = header + Data(label.utf8)
    let content = try Data(contentsOf: URL(filePath: input))

    let result: Data
    switch action {
    case "seal":
        let box = try AES.GCM.seal(content, using: key, authenticating: authenticated)
        guard let combined = box.combined else { throw SealFailure.usage }
        result = header + combined
    case "open":
        guard content.starts(with: header) else { throw SealFailure.notSealed(input) }
        do {
            let box = try AES.GCM.SealedBox(combined: content.dropFirst(header.count))
            result = try AES.GCM.open(box, using: key, authenticating: authenticated)
        } catch {
            throw SealFailure.wrongKeyOrChanged(input)
        }
    default:
        throw SealFailure.usage
    }
    try result.write(to: URL(filePath: output), options: .atomic)
}

do {
    try run(CommandLine.arguments)
} catch {
    FileHandle.standardError.write(Data("Seal: \(error)\n".utf8))
    exit(1)
}
