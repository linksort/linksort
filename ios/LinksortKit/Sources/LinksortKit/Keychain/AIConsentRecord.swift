import CryptoKit
import Foundation

/// The account's "yes" to AI, kept where the extensions can read it.
///
/// The extensions hold a token but not the user. The app leaves a fingerprint
/// of the token of the account that said yes in the shared defaults, and an
/// extension allows AI for a save only if it matches the token it is about to
/// use. No record, a "no", or another account's record all mean no AI.
public struct AIConsentRecord {
    static let key = "aiAllowedTokenFingerprint"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = LinksortConfig.sharedDefaults) {
        self.defaults = defaults
    }

    /// Follows the signed-in user; `nil` when nobody is signed in.
    public func update(for user: User?) {
        if let user, user.allowsAI, !user.token.isEmpty {
            defaults.set(Self.fingerprint(user.token), forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }

    public func allowsAI(token: String?) -> Bool {
        guard let token, !token.isEmpty else { return false }
        return defaults.string(forKey: Self.key) == Self.fingerprint(token)
    }

    private static func fingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
