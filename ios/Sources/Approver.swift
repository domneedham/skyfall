import CryptoKit
import Foundation
import LocalAuthentication
import SkyfallRemote

/// The key that says yes. It lives in the Secure Enclave, which uses it only
/// after Face ID (or the passcode), so an approval is this person's.
struct Approver: Sendable {
    let publicKey: Data
    private let stored: Data

    #if targetEnvironment(simulator)
    // The Simulator has no Face ID that guards a key.
    static func new() throws -> Approver {
        let key = P256.Signing.PrivateKey()
        return Approver(publicKey: key.publicKey.x963Representation, stored: key.rawRepresentation)
    }

    init(stored: Data) throws {
        let key = try P256.Signing.PrivateKey(rawRepresentation: stored)
        self.init(publicKey: key.publicKey.x963Representation, stored: stored)
    }
    #else
    static func new() throws -> Approver {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.privateKeyUsage, .userPresence], &error
        ) else { throw error!.takeRetainedValue() }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        return Approver(publicKey: key.publicKey.x963Representation, stored: key.dataRepresentation)
    }

    init(stored: Data) throws {
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored)
        self.init(publicKey: key.publicKey.x963Representation, stored: stored)
    }
    #endif

    private init(publicKey: Data, stored: Data) {
        self.publicKey = publicKey
        self.stored = stored
    }

    var data: Data { stored }

    /// Asks for Face ID; throws when the person cancels.
    func sign(_ question: RemoteQuestion, _ choice: Approval) async throws -> Data {
        let stored = stored
        // It blocks until the person has answered.
        return try await Task.detached {
            #if targetEnvironment(simulator)
            let key = try P256.Signing.PrivateKey(rawRepresentation: stored)
            #else
            let context = LAContext()
            context.localizedReason = question.detail
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored, authenticationContext: context)
            #endif
            return try key.signature(for: question.signedBytes(choice)).derRepresentation
        }.value
    }
}
