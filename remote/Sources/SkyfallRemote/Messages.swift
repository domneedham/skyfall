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
    /// Leave the open question unanswered with a no. Needs no signature:
    /// it can only make less happen.
    case decline(questionID: String)
    case approve(questionID: String, choice: Approval, signature: Data)
    /// Ask for one picture of the screen, at most this many pixels wide.
    case frame(maxWidth: Int)
}

public enum Approval: String, Codable, Sendable { case once, always }

/// Mac to phone.
public enum MacMessage: Codable, Equatable, Sendable {
    /// `hosts`: where the Mac can be reached now; they change over time.
    case welcome(macName: String, hosts: [String])
    /// The connection ends after this.
    case refused(String)
    case status(RemoteStatus)
    /// Something the phone asked for was not done.
    case notice(String)
    /// The screen is as in the last picture.
    case frameUnchanged
    case frameUnavailable(String)
}

public enum Remote { public static let version = 1 }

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
    public var phase = Phase.idle
    public var request: String?
    public var app: String?
    public var steps: [RemoteStep] = []
    /// One line about what goes on, or went wrong.
    public var line: String?
    public var isError = false
    /// The reply to a question, or the question back.
    public var answer: String?
    public var question: RemoteQuestion?
    public var canUndo = false
    /// Nobody can click on a locked Mac.
    public var isLocked = false

    public init() {}

    public var isBusy: Bool { phase == .working || phase == .asking || phase == .paused }
}
