import CryptoKit
import Foundation
import Network
import Testing
@testable import SkyfallRemote

@Suite struct RemoteTests {
    @Test("A pairing survives its link", arguments: 0..<20)
    func pairing(_: Int) throws {
        let pairing = Pairing.new(macName: "Mum & Dad\u{2019}s Mac + 1", hosts: ["100.64.0.1", "mac.local"])
        #expect(Pairing(url: pairing.url) == pairing)
    }

    @Test("Bad links are refused", arguments: [
        "https://pair?id=a", "skyfall-remote://pair", "skyfall-remote://pair?id=a&key=AAAA&port=1&host=a",
        "skyfall-remote://pair?id=a&key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=&port=99999&host=a",
        "skyfall-remote://pair?id=a&key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=&port=80",
    ])
    func badLinks(link: String) { #expect(Pairing(url: URL(string: link)!) == nil) }

    @Test("A signature is for one question, one choice and one phone")
    func signatures() throws {
        let key = P256.Signing.PrivateKey()
        let question = RemoteQuestion(id: "1", title: "Send?", detail: "Click Send in Mail", isRisky: true, canAlwaysAllow: false)
        let signature = try key.signature(for: question.signedBytes(.once)).derRepresentation
        let publicKey = key.publicKey.x963Representation
        #expect(question.isApproved(.once, signature: signature, publicKey: publicKey))
        #expect(!question.isApproved(.always, signature: signature, publicKey: publicKey))
        #expect(!question.isApproved(.once, signature: signature, publicKey: P256.Signing.PrivateKey().publicKey.x963Representation))
        var other = question
        other.detail = "Click Delete in Mail"
        #expect(!other.isApproved(.once, signature: signature, publicKey: publicKey))
        // Moving a character between two fields is another question too.
        other = question
        other.title = "Send?C"
        other.detail = "lick Send in Mail"
        #expect(!other.isApproved(.once, signature: signature, publicKey: publicKey))
    }

    /// Echoes messages; returns the listener and its port.
    private func echo(_ pairing: Pairing) async throws -> (NWListener, UInt16) {
        let listener = try NWListener(using: RemoteLink.parameters(id: pairing.id, key: pairing.key))
        listener.newConnectionHandler = { connection in
            let link = RemoteLink(connection, limit: 1 << 16)
            link.start { event in
                if case .message(let body) = event, let text = try? JSONDecoder().decode(String.self, from: body) {
                    link.send(text)
                    link.sendPicture(Data(repeating: 7, count: 3_000_000))
                }
            }
        }
        let port = try await withCheckedThrowingContinuation { (done: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; done.resume(returning: listener.port!.rawValue)
                case .failed(let error): listener.stateUpdateHandler = nil; done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        return (listener, port)
    }

    @Test("Messages and pictures arrive whole over the encrypted link", .timeLimit(.minutes(1)))
    func roundTrip() async throws {
        var pairing = Pairing.new(macName: "Mac", hosts: ["127.0.0.1"])
        let (listener, port) = try await echo(pairing)
        defer { listener.cancel() }
        pairing.port = port
        let link = RemoteLink(to: "127.0.0.1", pairing: pairing)
        let events = AsyncStream<RemoteLink.Event> { stream in link.start { stream.yield($0) } }
        var text: String?
        for await event in events {
            switch event {
            case .ready: link.send("hello")
            case .message(let body): text = try JSONDecoder().decode(String.self, from: body)
            case .picture(let data):
                #expect(text == "hello")
                #expect(data == Data(repeating: 7, count: 3_000_000))
                link.close()
            case .closed: return
            }
        }
    }

    @Test("A link closed before it starts still says so", .timeLimit(.minutes(1)))
    func closedEarly() async {
        let link = RemoteLink(to: "127.0.0.1", pairing: .new(macName: "Mac", hosts: ["127.0.0.1"]))
        link.close()
        await withCheckedContinuation { done in
            link.start { if case .closed = $0 { done.resume() } }
        }
    }

    @Test("A wrong key gets no connection", .timeLimit(.minutes(1)))
    func wrongKey() async throws {
        let pairing = Pairing.new(macName: "Mac", hosts: ["127.0.0.1"])
        let (listener, port) = try await echo(pairing)
        defer { listener.cancel() }
        var wrong = Pairing.new(macName: "Mac", hosts: ["127.0.0.1"])
        wrong.id = pairing.id
        wrong.port = port
        let link = RemoteLink(to: "127.0.0.1", pairing: wrong)
        let events = AsyncStream<RemoteLink.Event> { stream in link.start { stream.yield($0) } }
        for await event in events {
            if case .ready = event { Issue.record("connected with a wrong key") }
            if case .closed = event { return }
        }
    }
}
