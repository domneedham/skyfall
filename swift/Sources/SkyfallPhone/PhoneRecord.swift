import Darwin
import Foundation
import SkyfallRemote
import SystemConfiguration

/// The one paired phone, kept in a file only this user can read.
public struct PhoneRecord: Codable, Equatable, Sendable {
    /// A pairing code that nobody used is worthless after this.
    static let codeLifetime: TimeInterval = 600

    public var pairing: Pairing
    public var createdAt: Date
    /// Set by the first phone that connects, and fixed from then on.
    public var phoneKey: Data?
    public var phoneName: String?

    public init(pairing: Pairing, createdAt: Date = Date()) {
        self.pairing = pairing
        self.createdAt = createdAt
    }

    public var isPaired: Bool { phoneKey != nil }

    public static func defaultURL() -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Skyfall/phone.json")
    }

    static func load(_ url: URL) -> PhoneRecord? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PhoneRecord.self, from: $0) }
    }

    /// Private from the first byte: the file holds the key.
    func save(_ url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let new = url.appendingPathExtension("new")
        try? files.removeItem(at: new)
        guard files.createFile(atPath: new.path, contents: try JSONEncoder().encode(self), attributes: [.posixPermissions: 0o600]),
            rename(new.path, url.path) == 0
        else { throw CocoaError(.fileWriteUnknown) }
    }
}

public enum MacAddresses {
    /// Tailscale first (reachable from anywhere), then this network.
    public static func current() -> [String] {
        var tailscale: [String] = [], local: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry = item?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0
            else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let host = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if host.hasPrefix("169.254.") { continue }
            if isTailscale(host) { tailscale.append(host) } else { local.append(host) }
        }
        let name = (SCDynamicStoreCopyLocalHostName(nil) as String?).map { ["\($0).local"] } ?? []
        return Array((tailscale + name + local).prefix(8))
    }

    /// 100.64.0.0/10
    public static func isTailscale(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    public static var macName: String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac" }
}
