import CryptoKit
import Foundation
import IOKit

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum Registry {
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private static func digest(_ kind: String, _ data: Data) -> String {
        SHA256.hash(data: Data("ezgame.device.v1.\(kind):".utf8) + data)
            .map { String(format: "%02x", $0) }.joined()
    }

    static func fingerprint() throws -> [String: String] {
        let platform = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard platform != 0 else { throw URLError(.resourceUnavailable) }
        defer { IOObjectRelease(platform) }
        guard let uuid = IORegistryEntryCreateCFProperty(platform, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String, UUID(uuidString: uuid) != nil else { throw URLError(.resourceUnavailable) }

        let interface = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, "en0"))
        guard interface != 0 else { throw URLError(.resourceUnavailable) }
        defer { IOObjectRelease(interface) }
        guard let builtin = IORegistryEntryCreateCFProperty(interface, "IOBuiltin" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool, builtin,
            let mac = IORegistryEntrySearchCFProperty(interface, kIOServicePlane, "IOMACAddress" as CFString,
                kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? Data,
            mac.count == 6, mac.contains(where: { $0 != 0 }) else { throw URLError(.resourceUnavailable) }
        return ["mac": digest("mac", mac), "machine": digest("uuid", Data(uuid.lowercased().utf8))]
    }

    static func verify(_ token: String) async throws -> Bool {
        guard token.count == 48, token.allSatisfy({ $0.isHexDigit }) else { return false }
        guard let url = URL(string: remoteRegistry), url.scheme == "https", url.host != nil else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(fingerprint())
        let (_, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 204: return true
        case 403: return false
        default: throw URLError(.badServerResponse)
        }
    }
}
