import Foundation
import Network
import SkyfallRemote
import SkyfallSession

// ---------------------------------------------------------------------------
// PhoneServer — the paired iPhone's way in
//
// Off until the person turns it on. A connection needs the key from the
// pairing code (RemoteLink); the first phone to connect is remembered by its
// public key, and no other is let in. What it asks for goes through the same
// session as a request typed at the Mac, with the same questions. A yes needs
// a signature over exactly the question asked, by a key that takes Face ID.
// ---------------------------------------------------------------------------

public final class PhoneServer: @unchecked Sendable {
    public struct State: Equatable, Sendable {
        public var record: PhoneRecord?
        public var isListening = false
        public var isConnected = false
        /// Why nobody can connect.
        public var problem: String?

        public init() {}
    }

    private struct Asked {
        var open: OpenQuestion
        var shown: RemoteQuestion
    }

    private let url: URL
    private let port: UInt16
    private let picture: @Sendable (Int) async -> Data?
    private let isLocked: @Sendable () -> Bool
    private let lock = NSLock()
    // Behind `lock`.
    private var state = State()
    private var listener: NWListener?
    private var links: [ObjectIdentifier: RemoteLink] = [:]
    private var active: RemoteLink?
    private weak var sessionValue: SkyfallSession?
    private var asked: Asked?
    private var awake: (any NSObjectProtocol)?
    private var onChange: (@Sendable (State) -> Void)?

    public init(
        url: URL = PhoneRecord.defaultURL(), port: UInt16 = Pairing.defaultPort,
        picture: @escaping @Sendable (Int) async -> Data?,
        isLocked: @escaping @Sendable () -> Bool = { ScreenPicture.screenIsLocked }
    ) {
        self.url = url
        self.port = port
        self.picture = picture
        self.isLocked = isLocked
        state.record = PhoneRecord.load(url)
    }

    deinit { listener?.cancel() }

    public var current: State { withLock { state } }

    /// The session requests go to; it changes when the app restarts it.
    public var session: SkyfallSession? {
        get { withLock { sessionValue } }
        set {
            let isConnected = withLock { () -> Bool in
                sessionValue = newValue
                asked = nil
                return active != nil
            }
            real(newValue)?.phoneIsConnected = isConnected
        }
    }

    public func observe(_ change: @escaping @Sendable (State) -> Void) {
        withLock { onChange = change }
        change(current)
    }

    // MARK: On, off, pairing

    /// Listen for the phone. Does nothing before there is a pairing.
    public func start() {
        guard let pairing = withLock({ listener == nil ? state.record?.pairing : nil }) else { return }
        do {
            let parameters = RemoteLink.parameters(id: pairing.id, key: pairing.key)
            parameters.allowLocalEndpointReuse = true
            let new = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
            new.newConnectionHandler = { [weak self] in self?.serve($0) }
            new.stateUpdateHandler = { [weak self, weak new] in
                guard let self, let new, self.withLock({ self.listener === new }) else { return }
                switch $0 {
                case .ready: self.change { $0.isListening = true; $0.problem = nil }
                case .waiting(let error): self.cannotListen(error)
                case .failed(let error):
                    // It does not come back by itself.
                    new.cancel()
                    self.withLock { self.listener = nil }
                    self.cannotListen(error)
                    let pairing = self.current.record?.pairing
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(3))
                        // Unless it was turned off or paired anew meanwhile.
                        guard let self, self.current.problem != nil, self.current.record?.pairing == pairing else { return }
                        self.start()
                    }
                default: break
                }
            }
            withLock { listener = new }
            new.start(queue: .global(qos: .userInitiated))
        } catch {
            cannotListen(error)
        }
    }

    private func cannotListen(_ error: any Error) {
        change {
            $0.isListening = false
            $0.problem = "Can\u{2019}t listen for the iPhone: \(error.localizedDescription)"
        }
    }

    public func stop() {
        let (old, open) = withLock { () -> (NWListener?, [RemoteLink]) in
            defer { listener = nil }
            return (listener, Array(links.values))
        }
        old?.cancel()
        open.forEach { $0.close() }
        change { $0.isListening = false; $0.problem = nil }
    }

    /// A new code. The old phone, if any, is out from now on.
    public func newPairing() {
        stop()
        save(PhoneRecord(pairing: .new(macName: MacAddresses.macName, port: port, hosts: MacAddresses.current())))
        start()
    }

    public func unpair() {
        stop()
        try? FileManager.default.removeItem(at: url)
        change { $0.record = nil }
    }

    private func save(_ record: PhoneRecord) {
        do {
            try record.save(url)
            change { $0.record = record; $0.problem = nil }
        } catch {
            change { $0.problem = "The pairing could not be saved: \(error.localizedDescription)" }
        }
    }

    // MARK: One connection

    private func serve(_ connection: NWConnection) {
        let link = RemoteLink(connection, limit: 64 << 10)
        let id = ObjectIdentifier(link)
        let accepted = withLock { () -> Bool in
            guard listener != nil, links.count < 8 else { return false }
            links[id] = link
            return true
        }
        guard accepted else { return connection.cancel() }
        let events = AsyncStream<RemoteLink.Event> { stream in
            link.start {
                stream.yield($0)
                if case .closed = $0 { stream.finish() }
            }
        }
        // Nobody may hold a place without saying who they are.
        let patience = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled, self?.withLock({ self?.active !== link }) == true { link.close() }
        }
        Task { [weak self] in
            var reporting: Task<Void, Never>?
            var lastPicture: Data?
            for await event in events {
                guard let self else { break }
                guard case .message(let body) = event else { continue }
                guard let message = try? JSONDecoder().decode(PhoneMessage.self, from: body) else {
                    link.close(with: MacMessage.refused("This version of the iPhone app does not fit Skyfall on the Mac."))
                    continue
                }
                guard self.withLock({ self.active === link }) else {
                    guard reporting == nil, self.greet(message, link) else { continue }
                    reporting = Task { [weak self] in await self?.report(to: link) }
                    continue
                }
                if case .frame(let width) = message {
                    // In turn with the other messages, but those take no time.
                    lastPicture = await self.sendPicture(width, to: link, last: lastPicture)
                } else {
                    self.handle(message, link)
                }
            }
            patience.cancel()
            reporting?.cancel()
            link.close()
            self?.ended(link)
        }
    }

    /// True when `message` is a greeting from the paired phone.
    private func greet(_ message: PhoneMessage, _ link: RemoteLink) -> Bool {
        func refuse(_ why: String) -> Bool {
            link.close(with: MacMessage.refused(why))
            return false
        }
        guard case .hello(let version, let device, let key) = message else { return refuse("Unexpected message.") }
        guard version == Remote.version else {
            return refuse("Update Skyfall on the Mac and the iPhone app to the same version.")
        }
        guard var record = current.record else { return refuse("Not paired.") }
        if let known = record.phoneKey {
            guard known == key else { return refuse("Another iPhone is paired with this Mac. Show a new code to pair this one.") }
        } else {
            guard Date().timeIntervalSince(record.createdAt) < PhoneRecord.codeLifetime else {
                return refuse("This code is too old. Show a new one on the Mac.")
            }
            guard key.count == 65 else { return refuse("Unexpected message.") }
            record.phoneKey = key
            record.phoneName = String(device.filter { !$0.isNewline }.prefix(40))
            save(record)
        }
        let old = withLock { () -> RemoteLink? in
            defer { active = link; asked = nil }
            if awake == nil {
                awake = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled], reason: "An iPhone shows this screen"
                )
            }
            return active
        }
        old?.close()
        real(session)?.phoneIsConnected = true
        change { $0.isConnected = true }
        link.send(MacMessage.welcome(macName: MacAddresses.macName, hosts: MacAddresses.current()))
        return true
    }

    private func ended(_ link: RemoteLink) {
        let wasActive = withLock { () -> Bool in
            links[ObjectIdentifier(link)] = nil
            guard active === link else { return false }
            active = nil
            asked = nil
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
            return true
        }
        guard wasActive else { return }
        real(session)?.phoneIsConnected = false
        change { $0.isConnected = false }
    }

    // MARK: Requests

    private func handle(_ message: PhoneMessage, _ link: RemoteLink) {
        func notice(_ text: String) { link.send(MacMessage.notice(text)) }
        guard let session, let real = real(session) else { return notice("Skyfall is still starting.") }
        switch message {
        case .hello, .frame: break
        case .submit(let text):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 2000 else { return notice("Say it in up to 2000 characters.") }
            guard !isLocked() else { return notice("The Mac is locked. Unlock it first.") }
            // A typed "yes" would answer it without Face ID.
            guard real.openQuestion == nil else { return notice("Answer the question first, or press Stop.") }
            real.replaceRequest(text)
        case .stop: session.globalStop()
        case .resume: session.resumeLiveRequest()
        case .undo:
            if !session.undoLastAction() { notice("There is nothing to undo.") }
        case .decline(let id):
            guard let asked = withLock({ asked }), asked.shown.id == id, real.openQuestion == asked.open else {
                return notice("That question is no longer open.")
            }
            session.cancelCurrentRequest()
        case .approve(let id, let choice, let signature):
            let (asked, key) = withLock { (asked, state.record?.phoneKey) }
            guard let asked, asked.shown.id == id else { return notice("That question is no longer open.") }
            guard let key, asked.shown.isApproved(choice, signature: signature, publicKey: key),
                choice == .once || asked.shown.canAlwaysAllow
            else { return notice("The approval could not be checked, so nothing was done.") }
            guard !isLocked() else { return notice("The Mac is locked. Unlock it first.") }
            if !real.approveFromPhone(asked.open, always: choice == .always) {
                notice("That question is no longer open.")
            }
        }
    }

    private func sendPicture(_ width: Int, to link: RemoteLink, last: Data?) async -> Data? {
        guard !isLocked() else {
            link.send(MacMessage.frameUnavailable("The Mac is locked."))
            return nil
        }
        guard let jpeg = await picture(min(max(width, 320), 3840)) else {
            link.send(MacMessage.frameUnavailable("Skyfall needs the Screen Recording permission on the Mac."))
            return nil
        }
        if jpeg == last { link.send(MacMessage.frameUnchanged) } else { link.sendPicture(jpeg) }
        return jpeg
    }

    // MARK: Status

    /// Tell the phone each time something it shows has changed.
    private func report(to link: RemoteLink) async {
        var last: RemoteStatus?
        while !Task.isCancelled {
            let status = status()
            if status != last { link.send(MacMessage.status(status)) }
            last = status
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func status() -> RemoteStatus {
        guard let session else {
            var status = RemoteStatus()
            status.line = "Skyfall is starting"
            return status
        }
        // The same question before and after: the snapshot describes that one.
        let before = real(session)?.openQuestion
        let snapshot = session.snapshot
        let open = real(session)?.openQuestion == before ? before : nil
        var status = RemoteStatus(snapshot)
        status.isLocked = isLocked()
        status.question = withLock {
            guard let open, let shown = RemoteQuestion(snapshot, open) else {
                asked = nil
                return nil
            }
            if let asked, asked.open == open { return asked.shown }
            asked = Asked(open: open, shown: shown)
            return shown
        }
        return status
    }

    // MARK: Small things

    private func real(_ session: SkyfallSession?) -> RealSession? { session?.currentDriver as? RealSession }

    private func change(_ edit: (inout State) -> Void) {
        let (new, tell) = withLock { () -> (State, (@Sendable (State) -> Void)?) in
            edit(&state)
            return (state, onChange)
        }
        tell?(new)
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

extension RemoteQuestion {
    /// Nil until the session has said what the question is about.
    init?(_ snapshot: SessionSnapshot, _ open: OpenQuestion) {
        guard snapshot.confirming, snapshot.permission == open.app, let details = snapshot.confirmDetails else { return nil }
        self.init(
            id: UUID().uuidString, title: open.app?.question ?? "Do this?", detail: details.summary,
            isRisky: open.app == nil, canAlwaysAllow: open.app?.bundleId != nil
        )
    }
}

extension RemoteStatus {
    init(_ snapshot: SessionSnapshot) {
        self.init()
        phase = if snapshot.request == nil {
            .idle
        } else if let response = snapshot.response {
            switch response {
            case .completed: .done
            case .cancelled: .stopped
            case .failed: .failed
            }
        } else if snapshot.confirming {
            .asking
        } else {
            snapshot.paused ? .paused : .working
        }
        request = snapshot.request?.text
        app = snapshot.target?.appName
        steps = snapshot.steps.map {
            let status: RemoteStep.Status = switch $0.status {
            case .completed: .done
            case .current: .current
            case .upcoming: .upcoming
            }
            return RemoteStep(title: $0.title, detail: $0.detail, status: status)
        }
        line = snapshot.statusText
        isError = snapshot.statusIsError
        answer = switch snapshot.proposedAction?.kind {
        case .answer, .decline: snapshot.proposedAction?.text
        case .ask: snapshot.proposedAction?.question
        default: snapshot.partialAnswer
        }
        canUndo = snapshot.undoOffer != nil
    }
}
