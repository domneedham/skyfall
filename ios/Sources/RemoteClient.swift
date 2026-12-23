import Foundation
import Observation
import SkyfallRemote
import UIKit
import UserNotifications

/// The phone's end: finds the Mac, keeps the connection, holds what it says.
@MainActor @Observable
final class RemoteClient {
    enum Connection: Equatable {
        case off, connecting, connected
        /// By the person, until they start again.
        case ended
        /// Tries again by itself.
        case lost(String)
        /// Does not: the Mac said no.
        case refused(String)
    }

    private(set) var pairing: Pairing?
    private(set) var connection = Connection.off { didSet { debugLog("connection: \(connection)") } }
    private(set) var status = RemoteStatus()
    /// Why there is no picture.
    private(set) var pictureProblem: String?
    /// The Mac's windows, the front one first.
    private(set) var windows: [RemoteWindow] = []
    /// Touches and keys go to the Mac.
    private(set) var isInControl = false
    var notice: String?
    @ObservationIgnored let screen = VideoScreen()

    /// Kept, so that opening the app again does not connect.
    @ObservationIgnored private var isEnded = UserDefaults.standard.bool(forKey: "sessionEnded") {
        didSet { UserDefaults.standard.set(isEnded, forKey: "sessionEnded") }
    }
    @ObservationIgnored private var approver: Approver?
    @ObservationIgnored private var link: RemoteLink?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var challenge = Data()
    @ObservationIgnored private var afterUnlock: (() -> Void)?
    @ObservationIgnored private var asksForRestart = false
    @ObservationIgnored private var wantsDetail = false
    /// The Mac has accepted Face ID for this connection.
    @ObservationIgnored private var isUnlocked = false
    /// The app was left while a request ran.
    @ObservationIgnored private var isAway = false
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private let follower = Follower()
    @ObservationIgnored private var following: Task<Void, Never>?

    init() {
        #if DEBUG
        // Shows the screens without a Mac; see docs/PHONE.md.
        if let demo = UserDefaults.standard.string(forKey: "demo") {
            showDemo(demo)
            return
        }
        #endif
        guard let saved = Keychain.read("pairing"), let pairing = try? JSONDecoder().decode(Pairing.self, from: saved),
            let approver = Keychain.read("approver").flatMap({ try? Approver(stored: $0) })
        else { return }
        self.pairing = pairing
        self.approver = approver
        if isEnded { connection = .ended }
    }

    // MARK: Pairing

    func pair(_ new: Pairing) {
        disconnect()
        do {
            let approver = try Approver.new()
            guard Keychain.write("approver", approver.data), save(new) else {
                notice = "The pairing could not be saved on this iPhone."
                return
            }
            self.approver = approver
            isEnded = false
            pairing = new
            connect()
        } catch {
            notice = "Set a passcode on this iPhone first: approving steps on your Mac needs Face ID or the passcode."
        }
    }

    func unpair() {
        isEnded = false
        disconnect()
        Keychain.write("pairing", nil)
        Keychain.write("approver", nil)
        pairing = nil
        approver = nil
        status = RemoteStatus()
        screen.clear()
        Library.shared.clearHistory()
    }

    /// Stop what the Mac does, let go of it, and stay away until the person is back.
    func endSession() {
        let last = connection == .connected && status.isBusy ? link : nil
        isEnded = true
        // Closes once the message is out; `disconnect` would be too early.
        if let last {
            last.close(with: PhoneMessage.stop)
            link = nil
        }
        disconnect()
        connection = .ended
        isAway = false
        endBackground()
        status = RemoteStatus()
        pictureProblem = nil
        screen.clear()
    }

    /// Face ID first: ending would keep nobody out otherwise.
    func startSession() async {
        guard isEnded else { return connect() }
        guard let approver, (try? await approver.sign(Data("skyfall-session-1".utf8), reason: "Connect to your Mac.")) != nil
        else { return }
        isEnded = false
        connect()
    }

    private func save(_ pairing: Pairing) -> Bool {
        (try? JSONEncoder().encode(pairing)).map { Keychain.write("pairing", $0) } ?? false
    }

    // MARK: Foreground and background

    func becameActive() {
        isAway = false
        endBackground()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        if connection == .connected { startVideo() } else { connect() }
    }

    /// The last moment in which iOS takes a request to go on in the background.
    func willLeave() { if connection == .connected, status.isBusy { startFollower() } }

    /// The Mac's screen is not sent to a phone in a pocket. A request that runs
    /// is followed to its end, or for about half a minute when iOS does not
    /// let the follower start.
    func wentToBackground() {
        // A demo stays as it is.
        guard approver != nil else { return }
        isInControl = false
        guard connection == .connected, status.isBusy else { return disconnect() }
        isAway = true
        link?.send(PhoneMessage.stopVideo)
        screen.reset()
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isAway, !self.follower.isRunning { self.leave() }
                self.endBackground()
            }
        }
        if background == .invalid, !follower.isRunning { leave() }
    }

    /// Nothing more to wait for.
    private func leave() {
        isAway = false
        disconnect()
        endBackground()
    }

    private func startFollower() {
        guard !follower.isRunning else { return }
        follower.start(title: status.request ?? "Your Mac is working", subtitle: "Working on your Mac") { [weak self] in
            guard let self else { return }
            // By iOS or by the person: it does not say. The Mac is not stopped.
            guard isAway else { return }
            Task {
                if self.status.isBusy { await self.notify("Your Mac carries on", "Open Skyfall to see how it goes.") }
                if self.isAway { self.leave() }
            }
        }
    }

    /// While a request runs: what the Lock Screen shows of it.
    private func follow() {
        guard following == nil else { return }
        following = Task { [weak self] in
            var unreachable = 0
            for second in 1... {
                try? await Task.sleep(for: .seconds(1))
                guard let self, status.isBusy, !Task.isCancelled else { break }
                // Most requests end sooner, and need none.
                if second == 2, !isAway { startFollower() }
                follower.update(title: status.request ?? "", subtitle: progressLine, steps: status.steps)
                unreachable = connection == .connected ? 0 : unreachable + 1
                if isAway, unreachable > 60 {
                    await notify("Lost your Mac", "Open Skyfall to connect again.")
                    if isAway { leave() }
                    break
                }
            }
            // The last notification first: iOS may suspend the app right after.
            for _ in 0..<30 where self?.isAway == true { try? await Task.sleep(for: .milliseconds(100)) }
            self?.follower.finish()
            self?.following = nil
        }
    }

    private var progressLine: String {
        if status.phase == .asking { return "Needs your approval" }
        if connection != .connected { return "Looking for your Mac\u{2026}" }
        return status.line ?? status.steps.first { $0.status == .current }?.title ?? "Working on your Mac"
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func notify(_ title: String, _ body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .active
        // A new one takes the place of the last.
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "status", content: content, trigger: nil))
    }

    // MARK: Connection

    func connect() {
        guard running == nil, !isEnded, pairing != nil, approver != nil else { return }
        running = Task { [weak self] in
            var wait = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                connection = .connecting
                let wasConnected = await runOnce()
                guard !Task.isCancelled else { return }
                if case .refused = connection { break }
                wait = wasConnected ? 1 : min(wait * 2, 8)
                try? await Task.sleep(for: .seconds(wait))
            }
            self?.running = nil
        }
    }

    func disconnect() {
        guard pairing == nil || approver != nil else { return }
        running?.cancel()
        running = nil
        link?.close()
        link = nil
        isInControl = false
        isUnlocked = false
        windows = []
        connection = isEnded ? .ended : .off
    }

    func retry() {
        disconnect()
        connect()
    }

    /// One connection from start to end; true when the Mac was reached.
    private func runOnce() async -> Bool {
        guard let pairing, let approver else { return false }
        guard let (link, events) = await Self.reach(pairing) else {
            guard !Task.isCancelled else { return false }
            connection = .lost("Can\u{2019}t reach \(pairing.macName). Is it awake, with Skyfall running?")
            return false
        }
        guard !Task.isCancelled else {
            link.close()
            return false
        }
        self.link = link
        screen.reset()
        link.send(PhoneMessage.hello(version: Remote.version, device: UIDevice.current.name, publicKey: approver.publicKey))
        var welcome = false
        for await event in events {
            guard self.link === link else { break }
            switch event {
            case .message(let body):
                guard let message = try? JSONDecoder().decode(MacMessage.self, from: body) else { continue }
                if case .welcome = message { welcome = true }
                receive(message)
            case .video(let data):
                guard let packet = VideoPacket(data: data) else { continue }
                link.send(PhoneMessage.videoAck(id: packet.id))
                if screen.show(packet) {
                    asksForRestart = false
                    if pictureProblem != nil { pictureProblem = nil }
                } else if !asksForRestart {
                    asksForRestart = true
                    link.send(PhoneMessage.videoRestart)
                }
            case .ready, .closed: break
            }
        }
        guard self.link === link else { return welcome }
        self.link = nil
        isInControl = false
        isUnlocked = false
        windows = []
        if case .refused = connection { return welcome }
        connection = .lost(welcome ? "The connection was lost." : "\(pairing.macName) did not accept the connection.")
        return welcome
    }

    private func receive(_ message: MacMessage) {
        switch message {
        case .welcome(let name, let hosts, let challenge):
            self.challenge = challenge
            isInControl = false
            isUnlocked = false
            connection = .connected
            if var pairing {
                pairing.macName = name
                // What worked before may work again on that network.
                pairing.hosts = Array((hosts + pairing.hosts.filter { !hosts.contains($0) }).prefix(8))
                if pairing != self.pairing, save(pairing) { self.pairing = pairing }
            }
            if !isAway { startVideo() }
        case .refused(let why):
            connection = .refused(why)
        case .status(let new):
            changed(to: new)
        case .notice(let text):
            notice = text
        case .windows(let list):
            windows = list
        case .videoUnavailable(let why):
            pictureProblem = why
        case .controlUnlocked:
            isUnlocked = true
            afterUnlock?()
            afterUnlock = nil
        }
    }

    private func changed(to new: RemoteStatus) {
        let old = status
        status = new
        if new.isLocked { isInControl = false }
        if new.isBusy { follow() }
        if let question = new.question, question != old.question {
            if isAway {
                Task { await notify(question.title, question.detail) }
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
        let outcome: PastRequest.Outcome
        switch new.phase {
        case .done: outcome = .done
        case .stopped: outcome = .stopped
        case .failed: outcome = .failed
        default: return
        }
        guard let id = new.requestID, let text = new.request else { return }
        let detail = new.answer ?? (outcome == .done ? nil : new.line)
        Library.shared.add(PastRequest(id: id, text: text, outcome: outcome, detail: detail, at: Date()))
        if isAway, old.isBusy {
            Task {
                // iOS may suspend the app as soon as the background time is given back.
                await notify(outcome == .done ? "Done" : outcome == .stopped ? "Stopped" : "Not finished", detail ?? text)
                // Back in the app meanwhile: stay connected.
                if isAway { leave() }
            }
        }
    }

    // MARK: Picture

    private func startVideo() { link?.send(PhoneMessage.startVideo(maxWidth: wantsDetail ? 3840 : 1920)) }

    /// Zoomed in: ask for the Mac's full resolution.
    func setDetail(_ wanted: Bool) {
        guard wanted != wantsDetail else { return }
        wantsDetail = wanted
        if connection == .connected { startVideo() }
    }

    // MARK: Requests

    func submit(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        send(.submit(text: text))
        // Asked when it is clear what for.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func send(_ message: PhoneMessage) {
        guard connection == .connected, let link else {
            notice = "Not connected to your Mac."
            return
        }
        link.send(message)
    }

    func approve(_ question: RemoteQuestion, _ choice: Approval) async {
        guard let approver, let signature = try? await approver.sign(question.signedBytes(choice), reason: question.detail)
        else { return }
        send(.approve(questionID: question.id, choice: choice, signature: signature))
    }

    /// Take the mouse and keyboard, after Face ID; then `action`.
    func takeControl(then action: @escaping () -> Void = {}) {
        unlock { [weak self] in
            self?.isInControl = true
            action()
        }
    }

    /// Bring a window of the Mac to the front.
    func raise(_ window: RemoteWindow) {
        guard window.id != windows.first?.id else { return }
        unlock { [weak self] in self?.send(.raiseWindow(id: window.id)) }
    }

    /// Face ID, once for each connection.
    private func unlock(then action: @escaping () -> Void) {
        guard connection == .connected else { return }
        if isUnlocked { return action() }
        Task {
            let challenge = challenge
            guard let approver, let signature = try? await approver.sign(
                Remote.controlBytes(challenge), reason: "Control your Mac from this iPhone."
            ), challenge == self.challenge else { return }
            afterUnlock = action
            send(.unlockControl(signature: signature))
        }
    }

    /// Back to only looking. The Mac still trusts this connection.
    func releaseControl() { isInControl = false }

    /// Mouse and keyboard; nothing while only looking.
    func act(_ message: PhoneMessage) {
        guard isInControl, let link else { return }
        link.send(message)
    }

    /// Try all addresses at once; the first that answers wins.
    private static func reach(_ pairing: Pairing) async -> (RemoteLink, AsyncStream<RemoteLink.Event>)? {
        await withTaskGroup(of: (RemoteLink, AsyncStream<RemoteLink.Event>)?.self) { group in
            for host in pairing.hosts {
                group.addTask {
                    let link = RemoteLink(to: host, pairing: pairing)
                    let (events, feed) = AsyncStream.makeStream(of: RemoteLink.Event.self)
                    let isReady = await withTaskCancellationHandler {
                        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                            let once = Once(done)
                            link.start { event in
                                feed.yield(event)
                                switch event {
                                case .ready: once.resume(true)
                                case .closed:
                                    once.resume(false)
                                    feed.finish()
                                default: break
                                }
                            }
                        }
                    } onCancel: {
                        link.close()
                    }
                    return isReady ? (link, events) : nil
                }
            }
            var winner: (RemoteLink, AsyncStream<RemoteLink.Event>)?
            for await result in group {
                guard let result else { continue }
                if winner == nil {
                    winner = result
                    group.cancelAll()
                } else {
                    result.0.close()
                }
            }
            return winner
        }
    }

    #if DEBUG
    private func showDemo(_ demo: String) {
        pairing = .new(macName: "Mac mini", hosts: ["127.0.0.1"])
        connection = .connected
        isInControl = demo == "control"
        windows = [
            RemoteWindow(id: 1, app: "Notes", title: "Shopping", x: 300 / 1720, y: 90 / 720, width: 1100 / 1720, height: 540 / 720),
            RemoteWindow(id: 2, app: "Safari", title: "YouTube", x: 0, y: 0, width: 0.4, height: 1),
        ]
        let size = CGSize(width: 1720, height: 720)
        screen.show(UIGraphicsImageRenderer(size: size, format: .init(for: .init(displayScale: 1))).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            context.fill(CGRect(x: 300, y: 90, width: 1100, height: 540))
            ("Notes" as NSString).draw(at: CGPoint(x: 340, y: 110), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 40)])
        })
        for (index, text) in ["Open Safari", "Go to youtube.com", "What is on the screen?"].enumerated() {
            Library.shared.add(PastRequest(
                id: "demo\(index)", text: text, outcome: index == 1 ? .failed : .done,
                detail: index == 2 ? "Safari shows the YouTube home page." : index == 1 ? "The page did not load." : nil,
                at: Date().addingTimeInterval(Double(index - 3) * 300)
            ))
        }
        status.request = "Open Notes"
        if demo == "busy" {
            status.phase = .working
            status.line = "Opening Notes"
        } else if demo == "ask" {
            status.phase = .done
            status.request = "Tidy this up"
            status.answer = "I\u{2019}m not sure what to do about \u{201C}Tidy this up\u{201D}. Can you say it another way?"
            status.asks = .words
            status.canAskClaude = true
        } else if demo == "check" {
            status.phase = .stopped
            status.request = "Close YouTube"
            status.answer = "I did \u{201C}press \u{2318}W\u{201D}. Did that work?"
            status.asks = .yesOrNo
            status.checksResult = true
            status.canAskClaude = true
            status.canUndo = true
        } else if demo == "question" {
            status.phase = .asking
            status.question = RemoteQuestion(
                id: "1", title: "Let Skyfall open and use Notes?", detail: "Open Notes", isRisky: false, canAlwaysAllow: true
            )
        }
    }
    #endif
}

/// Seen with `devicectl device process launch --console`; never has keys or requests.
func debugLog(_ text: @autoclosure () -> String) {
    #if DEBUG
    FileHandle.standardError.write(Data("[skyfall] \(text())\n".utf8))
    #endif
}

/// Resumes a continuation the first time only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

    func resume(_ value: Bool) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
