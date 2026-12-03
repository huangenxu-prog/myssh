import Foundation
import NIOCore
import NIOSSH
import Crypto

struct HostKeyChallenge: Equatable {
    let endpoint: String
    let key: String
    let changed: Bool
    var fingerprint: String {
        let fields = key.split(separator: " ")
        guard fields.count >= 2, let bytes = Data(base64Encoded: String(fields[1])) else { return key }
        return "SHA256:" + Data(SHA256.hash(data: bytes)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

enum HostKeyStore {
    private static let lock = NSLock()
    static func endpoint(host: String, port: Int) -> String {
        "[\(host.lowercased())]:\(port)"
    }
    private static func storageKey(_ endpoint: String) -> String { "myssh.knownHost.v1." + endpoint }
    static func load(_ endpoint: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return UserDefaults.standard.string(forKey: storageKey(endpoint)) ?? ""
    }
    static func save(_ key: String, endpoint: String) {
        lock.lock(); defer { lock.unlock() }
        UserDefaults.standard.set(key, forKey: storageKey(endpoint))
    }
    static func trustIfNew(_ key: String, endpoint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let defaults = UserDefaults.standard
        let old = defaults.string(forKey: storageKey(endpoint)) ?? ""
        guard old.isEmpty || old == key else { return false }
        defaults.set(key, forKey: storageKey(endpoint))
        return true
    }
}

private enum HostKeyError: Error { case untrusted }

final class KnownHostValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let endpoint: String
    private let known: NIOSSHPublicKey?
    private let lock = NSLock()
    private var rejected: HostKeyChallenge?
    init(endpoint: String, knownKey: String) throws {
        self.endpoint = endpoint
        known = knownKey.isEmpty ? nil : try NIOSSHPublicKey(openSSHPublicKey: knownKey)
    }
    var challenge: HostKeyChallenge? {
        lock.lock(); defer { lock.unlock() }
        return rejected
    }
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        if let known, known == hostKey {
            validationCompletePromise.succeed(())
            return
        }
        let candidate = String(openSSHPublicKey: hostKey)
        lock.lock()
        rejected = HostKeyChallenge(endpoint: endpoint, key: candidate, changed: known != nil)
        lock.unlock()
        // Reject before user authentication, so credentials are never sent to an untrusted key.
        validationCompletePromise.fail(HostKeyError.untrusted)
    }
}
