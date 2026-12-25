import Foundation

/// Answers the Safari extension's native messages (`token.js`):
/// `{type: "getToken" | "setToken" | "clearToken"}`.
public struct SafariExtensionHost {
    private let keychain: KeychainManaging
    private let consent: AIConsentRecord

    public init(keychain: KeychainManaging = KeychainManager(), consent: AIConsentRecord = AIConsentRecord()) {
        self.keychain = keychain
        self.consent = consent
    }

    public func reply(to message: [String: Any]) -> [String: Any] {
        let type = message["type"] as? String ?? ""
        var payload: [String: Any] = ["type": type]
        switch type {
        case "getToken":
            if let token = keychain.getToken(), !token.isEmpty {
                payload["token"] = token
                payload["allowsAI"] = consent.allowsAI(token: token)
            } else {
                payload["token"] = NSNull()
            }
        case "setToken":
            if let token = message["token"] as? String, !token.isEmpty {
                payload["ok"] = keychain.saveToken(token)
            } else {
                payload["ok"] = false
            }
        case "clearToken":
            consent.update(for: nil)
            payload["ok"] = keychain.deleteToken()
        default:
            payload["error"] = "Unknown message type"
        }
        return payload
    }
}
