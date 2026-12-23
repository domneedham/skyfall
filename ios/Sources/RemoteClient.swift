import Foundation
import Observation
import SkyfallRemote
import UIKit

/// The phone's end: finds the Mac, keeps the connection, holds what it says.
@MainActor @Observable
final class RemoteClient {
    enum Connection: Equatable {
        case off, connecting, connected
        /// Tries again by itself.
        case lost(String)
        /// Does not: the Mac said no.
        case refused(String)
    }

    private(set) var pairing: Pairing?
    private(set) var connection = Connection.off { didSet { debugLog("connection: \(connection)") } }
    private(set) var status = RemoteStatus()
    private(set) var picture: UIImage?
    /// Why there is no picture.
    private(set) var pictureProblem: String?
    var notice: String?

    /// Zoomed in: ask for the Mac's full resolution.
    @ObservationIgnored var wantsDetail = false
    @ObservationIgnored private var approver: Approver?
    @ObservationIgnored private var link: RemoteLink?
    @ObservationIgnored private var running: Task<Void, Never>?

    init() {
        #if DEBUG
        // Shows the screens without a Mac: `-demo idle|question`.
        if let demo = UserDefaults.standard.string(forKey: "demo") {
            showDemo(demo)
            return
        }
        #endif
        debugLog("pairing saved: \(Keychain.read("pairing") != nil), approver saved: \(Keychain.read("approver") != nil)")
        #if DEBUG
        if let data = Keychain.read("approver") {
            do { _ = try Approver(stored: data); debugLog("approver loads") } catch { debugLog("approver: \(error)") }
        }
        #endif
        guard let saved = Keychain.read("pairing"), let pairing = try? JSONDecoder().decode(Pairing.self, from: saved),
            let approver = Keychain.read("approver").flatMap({ try? Approver(stored: $0) })
        else { return }
        self.pairing = pairing
        self.approver = approver
    }

    #if DEBUG
    private func showDemo(_ demo: String) {
        pairing = .new(macName: "Mac mini", hosts: ["127.0.0.1"])
        connection = .connected
        picture = UIGraphicsImageRenderer(size: CGSize(width: 1920, height: 1080)).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
            UIColor.white.setFill()
            context.fill(CGRect(x: 300, y: 160, width: 1200, height: 760))
            ("Notes" as NSString).draw(at: CGPoint(x: 340, y: 190), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 48)])
        }
        guard demo == "question" else { return }
        status.phase = .asking
        status.request = "Open Notes"
        status.question = RemoteQuestion(
            id: "1", title: "Let Skyfall open and use Notes?", detail: "Open Notes in Notes", isRisky: false, canAlwaysAllow: true
        )
    }
    #endif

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
            pairing = new
            connect()
        } catch {
            notice = "Set a passcode on this iPhone first: approving steps on your Mac needs Face ID or the passcode."
        }
    }

    func unpair() {
        disconnect()
        Keychain.write("pairing", nil)
        Keychain.write("approver", nil)
        pairing = nil
        approver = nil
        status = RemoteStatus()
        picture = nil
    }

    private func save(_ pairing: Pairing) -> Bool {
        (try? JSONEncoder().encode(pairing)).map { Keychain.write("pairing", $0) } ?? false
    }

    // MARK: Connection

    func connect() {
        guard running == nil, pairing != nil, approver != nil else { return }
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
        // A demo stays as it is.
        guard pairing == nil || approver != nil else { return }
        running?.cancel()
        running = nil
        link?.close()
        link = nil
        connection = .off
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
        link.send(PhoneMessage.hello(version: Remote.version, device: UIDevice.current.name, publicKey: approver.publicKey))
        var welcome = false
        for await event in events {
            guard self.link === link else { break }
            switch event {
            case .message(let body):
                guard let message = try? JSONDecoder().decode(MacMessage.self, from: body) else { continue }
                if case .welcome = message { welcome = true }
                receive(message, link)
            case .picture(let data):
                // Decoded here, not while scrolling.
                picture = await Task.detached { UIImage(data: data)?.preparingForDisplay() }.value ?? picture
                pictureProblem = nil
                nextPicture(link, after: .milliseconds(60))
            case .ready, .closed: break
            }
        }
        guard self.link === link else { return welcome }
        self.link = nil
        if case .refused = connection { return welcome }
        connection = .lost(welcome ? "The connection was lost." : "\(pairing.macName) did not accept the connection.")
        return welcome
    }

    private func receive(_ message: MacMessage, _ link: RemoteLink) {
        switch message {
        case .welcome(let name, let hosts):
            connection = .connected
            if var pairing {
                pairing.macName = name
                // What worked before may work again on that network.
                pairing.hosts = Array((hosts + pairing.hosts.filter { !hosts.contains($0) }).prefix(8))
                if pairing != self.pairing, save(pairing) { self.pairing = pairing }
            }
            nextPicture(link, after: .zero)
        case .refused(let why):
            connection = .refused(why)
        case .status(let new):
            if new.question != nil, new.question != status.question {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
            status = new
        case .notice(let text):
            notice = text
        case .frameUnchanged:
            nextPicture(link, after: .milliseconds(250))
        case .frameUnavailable(let why):
            pictureProblem = why
            nextPicture(link, after: .seconds(2))
        }
    }

    /// Pictures are asked for one at a time, so a slow network gets fewer.
    private func nextPicture(_ link: RemoteLink, after delay: Duration) {
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.link === link else { return }
            link.send(PhoneMessage.frame(maxWidth: wantsDetail ? 3840 : 1920))
        }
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

    // MARK: Requests

    func send(_ message: PhoneMessage) {
        guard connection == .connected, let link else {
            notice = "Not connected to your Mac."
            return
        }
        link.send(message)
    }

    func approve(_ question: RemoteQuestion, _ choice: Approval) async {
        guard let approver, let signature = try? await approver.sign(question, choice) else { return }
        send(.approve(questionID: question.id, choice: choice, signature: signature))
    }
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
