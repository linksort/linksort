import SafariServices
import os.log
import LinksortKit

/// Native messaging host for the "Save to Linksort" Safari Web Extension.
///
/// The extension's `token.js` calls `browser.runtime.sendNativeMessage` with
/// `{type: "getToken" | "setToken" | "clearToken"}`. Tokens live in the Keychain
/// access group shared with the app and the Share Extension, so signing into the
/// app signs the Safari extension in too — and signing out signs it out.
///
/// Safari keeps this process alive across many messages, so nothing here may hold
/// on to a token: every request reads the Keychain afresh.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private let logger = Logger(subsystem: "com.linksort.Linksort", category: "SafariExtension")

    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        let type = message["type"] as? String ?? ""
        let keychain = KeychainManager()

        var payload: [String: Any] = ["type": type]
        switch type {
        case "getToken":
            if let token = keychain.getToken(), !token.isEmpty {
                payload["token"] = token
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
            payload["ok"] = keychain.deleteToken()
        default:
            payload["error"] = "Unknown message type"
            logger.error("Unknown native message type: \(type, privacy: .public)")
        }

        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: payload]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
