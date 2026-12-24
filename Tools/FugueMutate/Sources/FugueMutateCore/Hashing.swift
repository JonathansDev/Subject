import CryptoKit
import Foundation

public enum Hashing {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func sha256Prefix12(_ text: String) -> String {
        String(sha256Hex(text).prefix(12))
    }

    public static func mutantID(
        path: String,
        function: String,
        kind: MutantKind,
        original: String,
        occurrence: Int,
        strippedStatement: String
    ) -> String {
        let payload = [
            path,
            function,
            kind.rawValue,
            original,
            String(occurrence),
            strippedStatement,
        ].joined(separator: "\n")
        return sha256Prefix12(payload)
    }
}
