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
        let payload = SafariExtensionHost().reply(to: message)
        if payload["error"] != nil {
            logger.error("Unknown native message type: \(message["type"] as? String ?? "", privacy: .public)")
        }

        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: payload]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
