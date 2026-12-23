import Foundation
import Network

/// One encrypted connection between the phone and the Mac: TLS with the key
/// from the pairing code. Each side proves to the other that it has the key;
/// without it there is no connection at all.
///
/// On the wire: length (4 bytes, big endian), kind (1 byte), body.
public final class RemoteLink: @unchecked Sendable {
    public enum Event: Sendable {
        case ready
        /// A JSON message.
        case message(Data)
        /// A JPEG of the screen.
        case picture(Data)
        /// Comes once, last. The text is for the log or the person.
        case closed(String?)
    }

    private enum Kind: UInt8 { case message = 0, picture = 1 }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let limit: Int
    // Only touched on `queue`.
    private var handler: (@Sendable (Event) -> Void)?
    private var isClosed = false

    /// `limit`: the largest body accepted from the other side.
    public init(_ connection: NWConnection, limit: Int) {
        self.connection = connection
        self.limit = limit
        queue = DispatchQueue(label: "skyfall.remote.link")
    }

    /// The phone's end.
    public convenience init(to host: String, pairing: Pairing) {
        self.init(
            NWConnection(
                host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: pairing.port)!,
                using: Self.parameters(id: pairing.id, key: pairing.key)
            ),
            limit: 16 << 20
        )
    }

    public static func parameters(id: String, key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_add_pre_shared_key(options, dispatch(key), dispatch(Data(id.utf8)))
        sec_protocol_options_append_tls_ciphersuite(
            options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
        )
        // Pre-shared keys of this kind exist in TLS 1.2 only.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }

    private static func dispatch(_ data: Data) -> __DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }

    /// `handler` is called on the link's own queue, in order.
    public func start(_ handler: @escaping @Sendable (Event) -> Void) {
        queue.async { [self] in
            // Closed before it began: whoever waits must hear it.
            guard !isClosed else { return handler(.closed(nil)) }
            self.handler = handler
            // The connection keeps itself alive until it is cancelled.
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    self.handler?(.ready)
                    receive()
                case .waiting(let error), .failed(let error):
                    finish(error.localizedDescription)
                case .cancelled:
                    finish(nil)
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func send(_ message: some Encodable) {
        guard let body = try? JSONEncoder().encode(message) else { return }
        send(.message, body, last: false)
    }

    public func sendPicture(_ jpeg: Data) { send(.picture, jpeg, last: false) }

    /// Say why, then hang up.
    public func close(with message: some Encodable) {
        guard let body = try? JSONEncoder().encode(message) else { return close() }
        send(.message, body, last: true)
    }

    public func close() { queue.async { [self] in finish(nil) } }

    private func send(_ kind: Kind, _ body: Data, last: Bool) {
        var data = Data(capacity: body.count + 5)
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(kind.rawValue)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { [self] error in
            if last || error != nil { queue.async { self.finish(error?.localizedDescription) } }
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [self] header, _, _, error in
            guard let header, header.count == 5 else { return finish(error?.localizedDescription) }
            let bytes = [UInt8](header)
            let length = bytes[..<4].reduce(0) { $0 << 8 | Int($1) }
            guard let kind = Kind(rawValue: bytes[4]), length > 0, length <= limit else {
                return finish("unexpected data")
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { [self] body, _, _, error in
                guard let body, body.count == length else { return finish(error?.localizedDescription) }
                handler?(kind == .message ? .message(body) : .picture(body))
                if !isClosed { receive() }
            }
        }
    }

    private func finish(_ reason: String?) {
        guard !isClosed else { return }
        isClosed = true
        let handler = handler
        self.handler = nil
        connection.cancel()
        connection.stateUpdateHandler = nil
        handler?(.closed(reason))
    }
}
