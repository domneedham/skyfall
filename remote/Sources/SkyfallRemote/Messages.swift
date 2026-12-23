import CryptoKit
import Foundation

/// Phone to Mac.
public enum PhoneMessage: Codable, Equatable, Sendable {
    /// First on every connection. `publicKey` is the P-256 key (x963) whose
    /// private half needs Face ID; the Mac pins the first one after pairing.
    case hello(version: Int, device: String, publicKey: Data)
    case submit(text: String)
    case stop
    case resume
    case undo
    /// Have Claude do the last request. Only when `canAskClaude`: it sends the window's text.
    case askClaude
    /// Leave the open question unanswered with a no. Needs no signature:
    /// it can only make less happen.
    case decline(questionID: String)
    case approve(questionID: String, choice: Approval, signature: Data)
    /// Show the screen, at most this many pixels wide. Again with another
    /// width to change it.
    case startVideo(maxWidth: Int)
    case stopVideo
    /// Got this packet. The Mac sends only a few ahead of it, so a slow
    /// network gets fewer pictures and not later ones.
    case videoAck(id: UInt32)
    /// The picture is broken: start over with a complete one.
    case videoRestart
    /// Take the mouse and keyboard. The signature is over `Remote.controlBytes`.
    case unlockControl(signature: Data)
    case pointer(PointerAction)
    case type(text: String)
    case press(RemoteKey)
    /// Bring a window to the front. Needs `unlockControl` as the mouse does.
    case raiseWindow(id: UInt32)
}

/// The person's own hand on the Mac. Places are fractions of the display.
public enum PointerAction: Codable, Equatable, Sendable {
    /// `count` 2 is the second click of a double-click.
    case click(x: Double, y: Double, count: Int)
    case rightClick(x: Double, y: Double)
    case down(x: Double, y: Double)
    case drag(x: Double, y: Double)
    case up(x: Double, y: Double)
    /// How far the content moves with the finger, as a fraction of the display's height.
    case scroll(x: Double, y: Double, dx: Double, dy: Double)
}

public struct RemoteKey: Codable, Equatable, Sendable {
    /// One character, or return, escape, delete, tab, space, up, down, left, right.
    public var key: String
    /// command, shift, option, control
    public var modifiers: [String]

    public init(_ key: String, _ modifiers: [String] = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

public enum Approval: String, Codable, Sendable { case once, always }

/// Mac to phone.
public enum MacMessage: Codable, Equatable, Sendable {
    /// `hosts`: where the Mac can be reached now; they change over time.
    /// `challenge`: random, to be signed for `unlockControl`.
    case welcome(macName: String, hosts: [String], challenge: Data)
    /// The connection ends after this.
    case refused(String)
    case status(RemoteStatus)
    /// Something the phone asked for was not done.
    case notice(String)
    case videoUnavailable(String)
    case controlUnlocked
    /// While the screen is shown: its windows, the front one first.
    case windows([RemoteWindow])
}

public enum Remote {
    public static let version = 3

    /// What the phone signs to take the mouse and keyboard on this connection.
    public static func controlBytes(_ challenge: Data) -> Data { Data("skyfall-control-1".utf8) + challenge }

    public static func mayControl(_ signature: Data, challenge: Data, publicKey: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
            let signature = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(signature, for: controlBytes(challenge))
    }
}

/// A window; its place is in fractions of the display.
public struct RemoteWindow: Codable, Equatable, Identifiable, Sendable {
    public var id: UInt32
    public var app: String
    public var title: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(id: UInt32, app: String, title: String, x: Double, y: Double, width: Double, height: Double) {
        self.id = id
        self.app = app
        self.title = title
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct RemoteStep: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case done, current, upcoming }
    public var title: String
    public var detail: String?
    public var status: Status

    public init(title: String, detail: String? = nil, status: Status) {
        self.title = title
        self.detail = detail
        self.status = status
    }
}

/// A question only the person can answer.
public struct RemoteQuestion: Codable, Equatable, Sendable {
    /// Random, for this question on this connection.
    public var id: String
    public var title: String
    /// The exact step: action, target and app.
    public var detail: String
    /// Sending, deleting, buying and the like, not just the use of an app.
    public var isRisky: Bool
    public var canAlwaysAllow: Bool

    public init(id: String, title: String, detail: String, isRisky: Bool, canAlwaysAllow: Bool) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isRisky = isRisky
        self.canAlwaysAllow = canAlwaysAllow
    }

    /// What the phone signs: all that it showed, so that a yes to one question
    /// is no yes to another.
    public func signedBytes(_ choice: Approval) -> Data {
        var data = Data("skyfall-approve-1".utf8)
        for part in [id, title, detail, isRisky ? "risky" : "routine", choice.rawValue] {
            let bytes = Data(part.utf8)
            withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        return data
    }

    public func isApproved(_ choice: Approval, signature: Data, publicKey: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
            let signature = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(signature, for: signedBytes(choice))
    }
}

public struct RemoteStatus: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case idle, working, asking, paused, done, stopped, failed }
    public enum Asks: String, Codable, Sendable { case yesOrNo, words }
    public var phase = Phase.idle
    public var request: String?
    /// Tells two requests with the same words apart.
    public var requestID: String?
    public var app: String?
    /// The app in front now: where "scroll down" goes. Older Macs do not say.
    public var front: String?
    public var steps: [RemoteStep] = []
    /// One line about what goes on, or went wrong.
    public var line: String?
    public var isError = false
    /// The reply to a question, or the question back.
    public var answer: String?
    /// `answer` is a question back, and this is how to answer it. The answer is a request like any other.
    public var asks: Asks?
    /// `answer` asks whether what was done is all: yes is "all good".
    public var checksResult: Bool?
    public var question: RemoteQuestion?
    public var canUndo = false
    /// The Mac is stuck and offers to ask Claude. Older Macs do not say.
    public var canAskClaude: Bool?
    /// Nobody can click on a locked Mac.
    public var isLocked = false

    public init() {}

    public var isBusy: Bool { phase == .working || phase == .asking || phase == .paused }
}
