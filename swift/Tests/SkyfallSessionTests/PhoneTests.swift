import CoreMedia
import CryptoKit
import Foundation
import Testing
import VideoToolbox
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
    private var pictures: [VideoPacket] = []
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
            case .video(let data): self?.with { $0.pictures.append(VideoPacket(data: data)!) }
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
    /// As the app ends a session.
    func end() { link.close(with: PhoneMessage.stop) }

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
    var packets: [VideoPacket] { with { $0.pictures } }
    var windows: [String]? {
        with { $0.received.reversed().lazy.compactMap { if case .windows(let list) = $0 { list.map(\.app) } else { nil } }.first }
    }
    var isUnlocked: Bool { messages.contains(.controlUnlocked) }
    var challenge: Data? {
        with { $0.received.lazy.compactMap { if case .welcome(_, _, let challenge) = $0 { challenge } else { nil } }.first }
    }

    func unlock(key: P256.Signing.PrivateKey? = nil, challenge: Data? = nil) throws {
        let bytes = Remote.controlBytes(challenge ?? self.challenge!)
        send(.unlockControl(signature: try (key ?? self.key).signature(for: bytes).derRepresentation))
    }
    var isClosed: Bool { with { $0.closed } }
}

private final class FakeFeed: VideoFeed, @unchecked Sendable {
    private let lock = NSLock()
    private var values = (width: 0, acks: [UInt32](), restarts: 0, stopped: false)
    private var end: (@Sendable (String) -> Void)?

    var width: Int { lock.withLock { values.width } }
    var acks: [UInt32] { lock.withLock { values.acks } }
    var restarts: Int { lock.withLock { values.restarts } }
    var isStopped: Bool { lock.withLock { values.stopped } }

    func start(maxWidth: Int, onPacket: @escaping @Sendable (VideoPacket) -> Void, onEnd: @escaping @Sendable (String) -> Void) {
        lock.withLock { values.width = maxWidth; end = onEnd }
        onPacket(VideoPacket(id: UInt32(maxWidth), parameterSets: [Data([1])], body: Data([2])))
    }
    func acknowledge(_ id: UInt32) { lock.withLock { values.acks.append(id) } }
    func restart() { lock.withLock { values.restarts += 1 } }
    func stop() { lock.withLock { values.stopped = true } }
    func breakDown() { lock.withLock { end }?("broken") }
}

private final class Feeds: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeFeed] = []
    var all: [FakeFeed] { lock.withLock { made } }
    func new() -> FakeFeed { lock.withLock { made.append(FakeFeed()); return made.last! } }
}

private final class FakeInput: DirectInput, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    var problem: String? { nil }
    var done: [String] { lock.withLock { log } }
    private func add(_ text: String) { lock.withLock { log.append(text) } }
    func pointer(_ action: PointerAction) { add("\(action)") }
    func type(_ text: String) { add("type \(text)") }
    func press(_ key: RemoteKey) { add("press \(key.modifiers.joined()) \(key.key)") }
    func release() {}
}

private final class FakeWindows: WindowSource, @unchecked Sendable {
    private let lock = NSLock()
    private var list = ["Notes", "Safari"].enumerated().map {
        RemoteWindow(id: UInt32($0.offset + 1), app: $0.element, title: "", x: 0, y: 0, width: 0.5, height: 1)
    }
    func all() -> [RemoteWindow] { lock.withLock { list } }
    func raise(_ id: UInt32) {
        lock.withLock {
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            list.insert(list.remove(at: index), at: 0)
        }
    }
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
        let feeds = Feeds()
        let input = FakeInput()
        let windows = FakeWindows()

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
                video: { [feeds] in feeds.new() }, input: input, windows: windows, isLocked: { locked.value }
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

    @Test("Ending the session stops the request, the picture and the connection")
    func endsSession() async throws {
        let setup = try Setup()
        let phone = try await setup.phone()
        phone.send(.startVideo(maxWidth: 1000))
        try await eventually("video") { setup.feeds.all.count == 1 }
        _ = try await setup.question(phone, "click Search")
        phone.end()
        try await eventually("let go") { !setup.server.current.isConnected }
        try await eventually("stopped") { setup.harness.session.snapshot.response == .cancelled }
        #expect(setup.feeds.all[0].isStopped)
        #expect(!setup.harness.postedAnything())
        // Still paired: the same phone may come back.
        #expect(!(try await setup.phone(key: phone.key)).isClosed)
    }

    @Test("Ask Claude shows on the phone when it is offered, and is refused otherwise")
    func asksClaude() async throws {
        let setup = try Setup(policy: .always)
        let phone = try await setup.phone()
        phone.send(.askClaude)
        try await eventually("notice") { !phone.notices.isEmpty }
        #expect(phone.status?.canAskClaude == nil)

        let model = FakeModel()
        model.routeDecision = RouteDecision(route: .ask, p: 0.95)
        setup.harness.driver.modelOverride = model
        setup.harness.driver.claudeHelp = ClaudeHelpSettings(mode: .ask)
        setup.harness.driver.claudeProvider = { _ in #"{"action":"answer","text":"Claude says hello."}"# }
        phone.send(.submit(text: "Sort out the thing for tomorrow"))
        try await eventually("offer") { phone.status?.canAskClaude == true }
        phone.send(.askClaude)
        try await eventually("answer") { phone.status?.answer == "Claude says hello." }
        #expect(phone.status?.canAskClaude == nil)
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

    @Test("The screen is shown on request, in another size on request, and never while locked")
    func video() async throws {
        let setup = try Setup(policy: .always)
        let phone = try await setup.phone()
        try await Task.sleep(for: .milliseconds(250))
        #expect(setup.feeds.all.isEmpty)
        phone.send(.startVideo(maxWidth: 1920))
        try await eventually("packet") { phone.packets.map(\.id) == [1920] }
        phone.send(.videoAck(id: 1920))
        phone.send(.videoRestart)
        try await eventually("ack") { setup.feeds.all[0].acks == [1920] && setup.feeds.all[0].restarts == 1 }
        phone.send(.startVideo(maxWidth: 1920))
        phone.send(.startVideo(maxWidth: 99_999))
        try await eventually("larger") { phone.packets.map(\.id) == [1920, 3840] }
        #expect(setup.feeds.all[0].isStopped)
        #expect(!setup.feeds.all[1].isStopped)

        setup.locked.value = true
        phone.send(.submit(text: "click Search"))
        try await eventually("locked") { setup.feeds.all[1].isStopped && phone.notices.count == 1 && phone.status?.isLocked == true }
        #expect(!setup.harness.postedAnything())
        try await Task.sleep(for: .milliseconds(250))
        #expect(setup.feeds.all.count == 2)
        setup.locked.value = false
        try await eventually("back") { setup.feeds.all.count == 3 }

        setup.feeds.all[2].breakDown()
        try await eventually("reason") { phone.messages.contains(.videoUnavailable("broken")) }
        phone.send(.stopVideo)
        setup.server.stop()
        try await eventually("closed") { phone.isClosed }
    }

    @Test("Mouse and keyboard need a signature for this connection, and an unlocked Mac")
    func control() async throws {
        let setup = try Setup()
        let phone = try await setup.phone()
        phone.send(.pointer(.click(x: 0.5, y: 0.5, count: 1)))
        phone.send(.type(text: "rm"))
        phone.send(.press(RemoteKey("return")))
        try phone.unlock(key: P256.Signing.PrivateKey())
        try phone.unlock(challenge: Data(repeating: 0, count: 32))
        try await eventually("refused") { phone.notices.count == 5 }
        #expect(setup.input.done.isEmpty)
        #expect(!phone.isUnlocked)

        let first = phone.challenge!
        try phone.unlock()
        try await eventually("unlocked") { phone.isUnlocked }
        phone.send(.type(text: "hello"))
        phone.send(.press(RemoteKey("s", ["command"])))
        try await eventually("typed") { setup.input.done == ["type hello", "press command s"] }
        setup.locked.value = true
        phone.send(.type(text: "secret"))
        try await eventually("locked") { phone.notices.count == 6 }
        setup.locked.value = false

        // A new connection starts without control, and the old yes is no use.
        let again = try await setup.phone(key: phone.key)
        again.send(.type(text: "again"))
        try again.unlock(challenge: first)
        try await eventually("refused again") { again.notices.count == 2 }
        #expect(setup.input.done.count == 2)
    }

    @Test("Windows are told while the screen is shown, and raised only after Face ID")
    func windows() async throws {
        let setup = try Setup()
        let phone = try await setup.phone()
        try await Task.sleep(for: .milliseconds(500))
        #expect(phone.windows == nil)
        phone.send(.startVideo(maxWidth: 1920))
        try await eventually("windows") { phone.windows == ["Notes", "Safari"] }
        phone.send(.raiseWindow(id: 2))
        try await eventually("refused") { phone.notices.count == 1 }
        #expect(setup.windows.all().first?.app == "Notes")
        try phone.unlock()
        phone.send(.raiseWindow(id: 2))
        try await eventually("raised") { phone.windows == ["Safari", "Notes"] }
        // A locked Mac tells nothing about what is open.
        setup.locked.value = true
        try await eventually("locked") { phone.windows == [] }
    }

    @Test("Only real windows on this display, cut at its edge")
    func windowList() throws {
        func window(_ id: UInt32, _ frame: CGRect, layer: Int = 0, pid: pid_t = 5) -> [String: Any] {
            [
                kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
                kCGWindowOwnerName as String: "App", kCGWindowBounds as String: frame.dictionaryRepresentation,
            ]
        }
        let display = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let found = MacWindows.windows([
            window(1, CGRect(x: 500, y: 100, width: 400, height: 300)),
            window(2, CGRect(x: 0, y: 0, width: 400, height: 300), layer: 25),
            window(3, CGRect(x: 0, y: 0, width: 400, height: 300), pid: 9),
            window(4, CGRect(x: 0, y: 0, width: 100, height: 20)),
            window(5, CGRect(x: -100, y: 0, width: 400, height: 500)),
            window(6, CGRect(x: 900, y: 0, width: 800, height: 500)),
        ], in: display, ownPid: 9)
        try #require(found.map(\.id) == [1, 5])
        #expect([found[0].x, found[0].y, found[0].width, found[0].height] == [0.5, 0.2, 0.4, 0.6])
        #expect([found[1].x, found[1].width] == [0, 0.3])
    }

    @Test("Places stay on the display")
    func places() {
        let bounds = CGRect(x: 100, y: 50, width: 1000, height: 500)
        #expect(MacInput.place(0.5, 0.5, in: bounds) == CGPoint(x: 600, y: 300))
        #expect(MacInput.place(-3, 9, in: bounds) == CGPoint(x: 100, y: 549))
        #expect(MacInput.place(.nan, .infinity, in: bounds) == CGPoint(x: 100, y: 50))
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

/// Encoder, packets and the phone's decoder together.
@Suite(.serialized, .timeLimit(.minutes(1))) struct VideoTests {
    private final class Packets: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [VideoPacket] = []
        var all: [VideoPacket] { lock.withLock { list } }
        func add(_ packet: VideoPacket) { lock.withLock { list.append(packet) } }
    }

    /// Left half `left`, right half `right` bright.
    private func picture(_ left: UInt8, _ right: UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer
        )
        let picture = buffer!
        CVPixelBufferLockBaseAddress(picture, [])
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let luma = CVPixelBufferGetBaseAddressOfPlane(picture, 0)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<360 { for x in 0..<640 { luma[y * row + x] = x < 320 ? left : right } }
        memset(CVPixelBufferGetBaseAddressOfPlane(picture, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(picture, 1) * 180)
        CVPixelBufferUnlockBaseAddress(picture, [])
        return picture
    }

    private func brightness(_ picture: CVPixelBuffer) -> [Int] {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let luma = CVPixelBufferGetBaseAddressOfPlane(picture, 0)!.assumingMemoryBound(to: UInt8.self)
        return [Int(luma[180 * row + 100]), Int(luma[180 * row + 540])]
    }

    @Test("Pictures arrive as they were, and stop while nobody acknowledges them")
    func roundTrip() async throws {
        let packets = Packets()
        let encoder = VideoEncoder { packets.add(VideoPacket(data: $0.data)!) }
        for step in 0..<12 {
            nonisolated(unsafe) let next = picture(UInt8(40 + step * 10), 200)
            encoder.queue.sync { encoder.add(next) }
        }
        try await eventually("four packets") { packets.all.count == VideoEncoder.ahead }
        try await Task.sleep(for: .milliseconds(600))
        #expect(packets.all.count == VideoEncoder.ahead)
        #expect(packets.all.map(\.isKeyframe) == [true, false, false, false])

        // The newest picture was kept, those between were skipped.
        encoder.acknowledge(packets.all.last!.id)
        try await eventually("the last picture") { packets.all.count > VideoEncoder.ahead }
        encoder.restart()
        try await eventually("a new start") { packets.all.last!.isKeyframe }

        var format: CMVideoFormatDescription?
        var session: VTDecompressionSession?
        var shown: [[Int]] = []
        for packet in packets.all {
            if let new = packet.format() {
                format = new
                if session == nil {
                    VTDecompressionSessionCreate(
                        allocator: nil, formatDescription: new, decoderSpecification: nil,
                        imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary,
                        outputCallback: nil, decompressionSessionOut: &session
                    )
                }
            }
            let current = try #require(format)
            let sample = try #require(packet.sampleBuffer(current))
            let decoder = try #require(session)
            nonisolated(unsafe) var result: [Int]?
            VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { _, _, picture, _, _ in
                result = picture.map { brightness($0) }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(decoder)
            shown.append(try #require(result))
        }
        for (got, wanted) in zip(shown.last!, [150, 200]) { #expect(abs(got - wanted) <= 4, "\(shown)") }
        encoder.stop()
    }

    @Test("Damaged packets are refused")
    func damaged() {
        let whole = VideoPacket(id: 7, parameterSets: [Data([1, 2]), Data([3])], body: Data([4, 5])).data
        #expect(VideoPacket(data: whole)?.body == Data([4, 5]))
        for length in 0..<(whole.count - 1) { #expect(VideoPacket(data: whole.prefix(length)) == nil) }
    }
}
