import CryptoKit
import Foundation
import Testing
import SkyfallCore
import SkyfallRemote
@testable import SkyfallPhone
@testable import SkyfallSession

/// A phone at the end of a real, encrypted connection on this Mac.
private final class Phone: @unchecked Sendable {
    let key: P256.Signing.PrivateKey
    private let link: RemoteLink
    private let lock = NSLock()
    private var received: [MacMessage] = []
    private var pictures: [Data] = []
    private var closed = false

    init(_ pairing: Pairing, key: P256.Signing.PrivateKey = .init(), greets: Bool = true) {
        self.key = key
        link = RemoteLink(to: "127.0.0.1", pairing: pairing)
        let publicKey = key.publicKey.x963Representation
        link.start { [weak self, link] event in
            switch event {
            case .ready:
                if greets { link.send(PhoneMessage.hello(version: Remote.version, device: "Test phone", publicKey: publicKey)) }
            case .message(let body): self?.with { $0.received.append(try! JSONDecoder().decode(MacMessage.self, from: body)) }
            case .picture(let data): self?.with { $0.pictures.append(data) }
            case .closed: self?.with { $0.closed = true }
            }
        }
    }

    deinit { link.close() }

    private func with<T>(_ body: (Phone) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    func send(_ message: PhoneMessage) { link.send(message) }

    func approve(_ question: RemoteQuestion, _ choice: Approval = .once, signing: Approval? = nil, key: P256.Signing.PrivateKey? = nil) throws {
        let signature = try (key ?? self.key).signature(for: question.signedBytes(signing ?? choice)).derRepresentation
        send(.approve(questionID: question.id, choice: choice, signature: signature))
    }

    var status: RemoteStatus? {
        with { $0.received.reversed().lazy.compactMap { if case .status(let status) = $0 { status } else { nil } }.first }
    }
    var notices: [String] { with { $0.received.compactMap { if case .notice(let text) = $0 { text } else { nil } } } }
    var refusal: String? { with { $0.received.lazy.compactMap { if case .refused(let text) = $0 { text } else { nil } }.first } }
    var isWelcome: Bool { with { $0.received.contains { if case .welcome = $0 { true } else { false } } } }
    var messages: [MacMessage] { with { $0.received } }
    var pictureCount: Int { with { $0.pictures.count } }
    var isClosed: Bool { with { $0.closed } }
}

private func eventually(_ what: String, _ condition: () -> Bool) async throws {
    for _ in 0..<500 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw SkyfallError("never: \(what)")
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct PhoneTests {
    private final class Setup {
        let harness: LiveHarness
        let server: PhoneServer
        let url: URL
        let locked: Locked

        final class Locked: @unchecked Sendable { var value = false }

        init(policy: ActingPolicy = .ask) throws {
            let tree = SkyfallCore.repoRoot().appendingPathComponent("tests/fixtures/skyfall_fixture_tree.txt")
            harness = LiveHarness(tree: tree, elements: try parseTreeFile(tree), appName: "Skyfall Fixture")
            harness.session.setActingPolicy(policy)
            url = FileManager.default.temporaryDirectory.appendingPathComponent("phone-\(UUID().uuidString).json")
            let locked = Locked()
            self.locked = locked
            server = PhoneServer(
                // Below the ports the system hands out.
                url: url, port: UInt16.random(in: 20_000...30_000),
                picture: { Data("picture \($0)".utf8) }, isLocked: { locked.value }
            )
            server.session = harness.session
            server.newPairing()
        }

        deinit {
            server.stop()
            try? FileManager.default.removeItem(at: url)
        }

        var pairing: Pairing { server.current.record!.pairing }

        func listening() async throws { try await eventually("listening: \(server.current.problem ?? "no problem")") { server.current.isListening } }

        func phone(key: P256.Signing.PrivateKey = .init()) async throws -> Phone {
            try await listening()
            let phone = Phone(pairing, key: key)
            try await eventually("welcome") { phone.isWelcome }
            return phone
        }

        func question(_ phone: Phone, _ request: String) async throws -> RemoteQuestion {
            phone.send(.submit(text: request))
            try await eventually("question") { phone.status?.question != nil }
            return phone.status!.question!
        }
    }

    @Test("The first phone is remembered, another is refused, a new code starts over")
    func pinning() async throws {
        let setup = try Setup()
        let first = try await setup.phone()
        #expect(setup.server.current.isConnected)
        #expect(setup.server.current.record?.phoneName == "Test phone")
        let mode = try FileManager.default.attributesOfItem(atPath: setup.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let other = Phone(setup.pairing)
        try await eventually("refusal") { other.refusal != nil }
        #expect(!other.isWelcome)
        #expect(!first.isClosed)

        // The same phone may come back, for example from another network.
        let again = try await setup.phone(key: first.key)
        try await eventually("old connection ends") { first.isClosed }
        #expect(!again.isClosed)

        let old = setup.pairing
        setup.server.newPairing()
        try await eventually("cut off") { again.isClosed }
        try await setup.listening()
        let late = Phone(old, key: first.key)
        try await eventually("no connection") { late.isClosed }
        #expect(!late.isWelcome)
        // The new code works at once, on the same port.
        #expect(!(try await setup.phone()).isClosed)
    }

    @Test("Nothing works before the greeting")
    func greeting() async throws {
        let setup = try Setup(policy: .always)
        try await setup.listening()
        let phone = Phone(setup.pairing, greets: false)
        phone.send(.submit(text: "click Search"))
        try await eventually("refusal") { phone.refusal != nil }
        #expect(setup.harness.session.snapshot.request == nil)
    }

    @Test("A request asks for the app on the phone and runs after a signed yes")
    func approves() async throws {
        let setup = try Setup()
        let phone = try await setup.phone()
        let question = try await setup.question(phone, "click Search")
        #expect(question.title.contains("Skyfall Fixture"))
        #expect(!question.isRisky)
        #expect(!setup.harness.postedAnything())
        try phone.approve(question)
        try await eventually("done") { phone.status?.phase == .done }
        #expect(setup.harness.postedAnything())
        #expect(setup.harness.driver.liveSettings.allowedApps.isEmpty)
    }

    @Test("Always allow is remembered")
    func always() async throws {
        let setup = try Setup()
        let phone = try await setup.phone()
        try phone.approve(try await setup.question(phone, "click Search"), .always)
        try await eventually("done") { phone.status?.phase == .done }
        #expect(setup.harness.driver.liveSettings.allowedApps["test.fixture"] != nil)
    }

    @Test("A yes that is not signed for this choice by this phone does nothing")
    func forged() async throws {
        let setup = try Setup()
        let phone = try await setup.phone()
        let question = try await setup.question(phone, "click Search")
        try phone.approve(question, key: P256.Signing.PrivateKey())
        try phone.approve(question, .always, signing: .once)
        phone.send(.approve(questionID: question.id, choice: .once, signature: Data()))
        phone.send(.submit(text: "yes"))
        try await eventually("four notices") { phone.notices.count == 4 }
        #expect(!setup.harness.postedAnything())
        #expect(phone.status?.question == question)
    }

    @Test("A risky step is asked on its own, cannot be always allowed, and no is no")
    func risky() async throws {
        let setup = try Setup(policy: .always)
        let phone = try await setup.phone()
        let question = try await setup.question(phone, "click Move to Trash")
        #expect(question.isRisky)
        #expect(!question.canAlwaysAllow)
        #expect(question.detail.contains("Move to Trash"))
        try phone.approve(question, .always)
        try await eventually("notice") { phone.notices.count == 1 }
        phone.send(.decline(questionID: question.id))
        try await eventually("stopped") { phone.status?.phase == .stopped }
        // The yes comes too late.
        try phone.approve(question)
        try await eventually("second notice") { phone.notices.count == 2 }
        #expect(!setup.harness.postedAnything())

        let next = try await setup.question(phone, "click Move to Trash")
        #expect(next.id != question.id)
        try phone.approve(next)
        try await eventually("done") { phone.status?.phase == .done }
        #expect(setup.harness.postedAnything())
    }

    @Test("Pictures come one per request; a locked Mac shows and does nothing")
    func pictures() async throws {
        let setup = try Setup(policy: .always)
        let phone = try await setup.phone()
        phone.send(.frame(maxWidth: 1000))
        try await eventually("picture") { phone.pictureCount == 1 }
        phone.send(.frame(maxWidth: 1000))
        try await eventually("unchanged") { phone.messages.contains(.frameUnchanged) }
        #expect(phone.pictureCount == 1)

        setup.locked.value = true
        phone.send(.frame(maxWidth: 1000))
        phone.send(.submit(text: "click Search"))
        try await eventually("locked") { phone.notices.count == 1 && phone.status?.isLocked == true }
        #expect(phone.messages.contains { if case .frameUnavailable = $0 { true } else { false } })
        #expect(phone.pictureCount == 1)
        #expect(!setup.harness.postedAnything())
    }

    @Test("Questions wait longer only while a phone is connected")
    func patience() async throws {
        let setup = try Setup()
        let phone = try await setup.phone()
        #expect(setup.harness.driver.phoneIsConnected)
        setup.server.stop()
        try await eventually("closed") { phone.isClosed && !setup.harness.driver.phoneIsConnected }
    }

    @Test("Tailscale addresses are told apart", arguments: [
        ("100.64.0.1", true), ("100.127.255.1", true), ("100.128.0.1", false), ("192.168.1.2", false), ("mac.local", false),
    ])
    func tailscale(host: String, isTailscale: Bool) { #expect(MacAddresses.isTailscale(host) == isTailscale) }
}
