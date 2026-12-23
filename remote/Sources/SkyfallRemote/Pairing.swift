import Foundation
import Security

/// Everything a phone needs to reach one Mac. The Mac shows it as a QR code;
/// whoever has it can connect, so it is a secret.
public struct Pairing: Codable, Equatable, Sendable {
    public static let scheme = "skyfall-remote"
    public static let defaultPort: UInt16 = 47823

    /// Names the key in the TLS handshake. Not secret.
    public var id: String
    /// 32 random bytes: the pre-shared key of the TLS connection.
    public var key: Data
    public var macName: String
    public var port: UInt16
    /// Addresses to try, in order of preference.
    public var hosts: [String]

    public init(id: String, key: Data, macName: String, port: UInt16, hosts: [String]) {
        self.id = id
        self.key = key
        self.macName = macName
        self.port = port
        self.hosts = hosts
    }

    public static func new(macName: String, port: UInt16 = defaultPort, hosts: [String]) -> Pairing {
        Pairing(id: UUID().uuidString, key: randomBytes(32), macName: macName, port: port, hosts: hosts)
    }

    public static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            fatalError("no random numbers")
        }
        return Data(bytes)
    }

    public var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "pair"
        parts.queryItems = [
            URLQueryItem(name: "id", value: id),
            // Base64url: "+" would come back as a space.
            URLQueryItem(name: "key", value: key.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")),
            URLQueryItem(name: "name", value: macName),
            URLQueryItem(name: "port", value: String(port)),
        ] + hosts.map { URLQueryItem(name: "host", value: $0) }
        return parts.url!
    }

    public init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == Self.scheme, parts.host == "pair"
        else { return nil }
        let items = parts.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let encoded = value("key")?.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let hosts = items.filter { $0.name == "host" }.compactMap(\.value).filter { !$0.isEmpty }
        guard let id = value("id"), !id.isEmpty, let key = encoded.flatMap({ Data(base64Encoded: $0) }), key.count == 32,
            let port = value("port").flatMap(UInt16.init), port > 0, !hosts.isEmpty
        else { return nil }
        self.init(id: id, key: key, macName: value("name") ?? "Mac", port: port, hosts: Array(hosts.prefix(8)))
    }
}
