import AppKit
import Foundation
import Network
import SkyfallCore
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
// So does taking the mouse and keyboard, once for each connection.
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
    private let video: @Sendable () -> any VideoFeed
    private let input: any DirectInput
    private let windows: any WindowSource
    private let isLocked: @Sendable () -> Bool
    private let lock = NSLock()
    // Behind `lock`.
    private var state = State()
    private var listener: NWListener?
    private var links: [ObjectIdentifier: RemoteLink] = [:]
    private var active: RemoteLink?
    private weak var sessionValue: SkyfallSession?
    private var asked: Asked?
    /// Of the active connection.
    private var challenge = Data()
    private var mayControl = false
    private var videoWidth: Int?
    private var feed: (any VideoFeed)?
    private var videoWaitsUntil = Date.distantPast
    private var awake: (any NSObjectProtocol)?
    private var onChange: (@Sendable (State) -> Void)?

    public init(
        url: URL = PhoneRecord.defaultURL(), port: UInt16 = Pairing.defaultPort,
        video: @escaping @Sendable () -> any VideoFeed = { ScreenVideo() }, input: any DirectInput = MacInput(),
        windows: any WindowSource = MacWindows(),
        isLocked: @escaping @Sendable () -> Bool = { ScreenVideo.screenIsLocked }
    ) {
        self.url = url
        self.port = port
        self.video = video
        self.input = input
        self.windows = windows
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
                self.handle(message, link)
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
        let challenge = Pairing.randomBytes(32)
        let (old, oldFeed) = withLock { () -> (RemoteLink?, (any VideoFeed)?) in
            defer {
                active = link
                asked = nil
                self.challenge = challenge
                mayControl = false
                videoWidth = nil
                feed = nil
                videoWaitsUntil = .distantPast
            }
            if awake == nil {
                awake = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled], reason: "An iPhone shows this screen"
                )
            }
            return (active, feed)
        }
        old?.close()
        oldFeed?.stop()
        input.release()
        real(session)?.phoneIsConnected = true
        change { $0.isConnected = true }
        link.send(MacMessage.welcome(macName: MacAddresses.macName, hosts: MacAddresses.current(), challenge: challenge))
        return true
    }

    private func ended(_ link: RemoteLink) {
        let (wasActive, oldFeed) = withLock { () -> (Bool, (any VideoFeed)?) in
            links[ObjectIdentifier(link)] = nil
            guard active === link else { return (false, nil) }
            defer { feed = nil }
            active = nil
            asked = nil
            mayControl = false
            videoWidth = nil
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
            return (true, feed)
        }
        guard wasActive else { return }
        oldFeed?.stop()
        input.release()
        real(session)?.phoneIsConnected = false
        change { $0.isConnected = false }
    }

    // MARK: Requests

    private func handle(_ message: PhoneMessage, _ link: RemoteLink) {
        func notice(_ text: String) { link.send(MacMessage.notice(text)) }
        switch message {
        case .startVideo(let width):
            let width = min(max(width, 320), 3840)
            let old = withLock { () -> (any VideoFeed)? in
                guard videoWidth != width else { return nil }
                defer { feed = nil }
                videoWidth = width
                videoWaitsUntil = .distantPast
                return feed
            }
            old?.stop()
            return updateVideo(link)
        case .stopVideo:
            let old = withLock { () -> (any VideoFeed)? in
                defer { feed = nil }
                videoWidth = nil
                return feed
            }
            old?.stop()
            return
        case .videoAck(let id): withLock { feed }?.acknowledge(id); return
        case .videoRestart: withLock { feed }?.restart(); return
        case .unlockControl(let signature):
            let (challenge, key) = withLock { (challenge, state.record?.phoneKey) }
            guard let key, Remote.mayControl(signature, challenge: challenge, publicKey: key) else {
                return notice("The approval could not be checked, so you can\u{2019}t control the Mac.")
            }
            withLock { mayControl = true }
            return link.send(MacMessage.controlUnlocked)
        case .pointer, .type, .press, .raiseWindow:
            guard withLock({ mayControl }) else { return notice("Controlling the Mac needs Face ID first.") }
            guard !isLocked() else { return notice("The Mac is locked. Unlock it first.") }
            if let problem = input.problem { return notice(problem) }
            takeOver()
            switch message {
            case .pointer(let action): input.pointer(action)
            case .type(let text): input.type(String(text.prefix(2000)))
            case .press(let key): input.press(key)
            case .raiseWindow(let id): windows.raise(id)
            default: break
            }
            return
        default: break
        }
        guard let session, let real = real(session) else { return notice("Skyfall is still starting.") }
        switch message {
        case .hello, .startVideo, .stopVideo, .videoAck, .videoRestart, .unlockControl, .pointer, .type, .press, .raiseWindow: break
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
        case .askClaude:
            guard !isLocked() else { return notice("The Mac is locked. Unlock it first.") }
            guard session.snapshot.claude == .offered, session.askClaude() else {
                return notice("There is nothing to ask Claude about.")
            }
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

    /// Two hands on one mouse: a request that is clicking right now stops when
    /// the person does something, as it does for the Mac's own mouse.
    private func takeOver() {
        guard let session else { return }
        let snapshot = session.snapshot
        if snapshot.request != nil, snapshot.response == nil, !snapshot.confirming, !snapshot.paused { session.globalStop() }
    }

    // MARK: Video

    /// Start what should run and does not; end what should not.
    private func updateVideo(_ link: RemoteLink) {
        let locked = isLocked()
        let (old, start) = withLock { () -> ((any VideoFeed)?, (any VideoFeed, Int)?) in
            guard active === link, let width = videoWidth else { return (nil, nil) }
            if locked {
                defer { feed = nil }
                return (feed, nil)
            }
            guard feed == nil, Date() >= videoWaitsUntil else { return (nil, nil) }
            let new = video()
            feed = new
            return (nil, (new, width))
        }
        if let old {
            old.stop()
            link.send(MacMessage.videoUnavailable("The Mac is locked."))
        }
        guard let (new, width) = start else { return }
        new.start(maxWidth: width) { [weak link] in
            link?.sendVideo($0.data)
        } onEnd: { [weak self, weak new, weak link] why in
            guard let self, let link else { return }
            let wasCurrent = self.withLock { () -> Bool in
                guard let new, self.feed === new else { return false }
                self.feed = nil
                self.videoWaitsUntil = Date().addingTimeInterval(2)
                return true
            }
            if wasCurrent { link.send(MacMessage.videoUnavailable(why)) }
        }
    }

    // MARK: Status

    /// Tell the phone each time something it shows has changed.
    private func report(to link: RemoteLink) async {
        var last: RemoteStatus?
        var lastWindows: [RemoteWindow] = []
        var round = 0
        while !Task.isCancelled {
            let status = status()
            if status != last { link.send(MacMessage.status(status)) }
            last = status
            updateVideo(link)
            // Three times a second, and only for a phone that looks.
            if round % 3 == 0 {
                let isShown = withLock { active === link && videoWidth != nil } && !status.isLocked
                let now = isShown ? windows.all() : []
                if now != lastWindows { link.send(MacMessage.windows(now)) }
                lastWindows = now
            }
            round += 1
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
        // Skyfall's own windows are never acted in.
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            status.front = front.localizedName
        }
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
            id: UUID().uuidString, title: open.app?.question ?? "Do this?",
            // Not "Open Notes in Notes".
            detail: details.target == details.app ? "\(details.action) \(details.app)" : details.summary,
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
        requestID = snapshot.request?.id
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
        if snapshot.proposedAction?.kind == .ask, snapshot.response != nil, let answer {
            asks = isYesNoQuestion(answer) ? .yesOrNo : .words
            if isResultCheck(answer) { checksResult = true }
        }
        canUndo = snapshot.undoOffer != nil
        if snapshot.claude == .offered, snapshot.response != nil { canAskClaude = true }
    }
}
