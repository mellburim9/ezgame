import CryptoKit
import Foundation

// Selected only when rebuilding the existing local test edition.
enum Registry {
    static func verify(_ token: String) async throws -> Bool {
        guard token.count == 48, token.allSatisfy({ $0.isHexDigit }),
              let executable = Bundle.main.executableURL else { return false }
        let folder = executable.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: folder.appendingPathComponent(".access/keys.json"))
        let entries = try JSONDecoder().decode([String: String].self, from: data)
        let hash = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        return entries.values.contains(hash)
    }
}
