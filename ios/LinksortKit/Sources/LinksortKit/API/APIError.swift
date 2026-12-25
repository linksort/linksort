import Foundation

/// Errors produced by `APIClient`.
///
/// Server errors are `{"message": "..."}` and/or per-field messages such as
/// `{"url": "This link has already been saved."}`. Field errors should be shown
/// inline on forms and `message` as a toast/alert.
public enum APIError: Error, Equatable, Sendable {
    /// 4xx/5xx with a decoded body.
    case server(status: Int, fields: [String: String])
    /// 401 — the token is invalid. The client should sign the user out.
    case unauthorized
    /// 402 with `code == "upgrade_required"`: the account's plan doesn't
    /// include the feature. The app answers it with its own Plus prompt. The
    /// server's `message` tells people to upgrade, so it is kept here for
    /// logging only and never shown (see `message`).
    case upgradeRequired(feature: String?, message: String)
    /// 403 with `code == "ai_consent_declined"`: the account has turned AI
    /// off, perhaps on another device.
    case aiConsentDeclined
    /// Transport-level failure (offline, DNS, timeout...).
    case network(String)
    /// The response could not be decoded.
    case decoding(String)
    /// The request was cancelled.
    case cancelled
    /// Anything else.
    case unknown(String)

    public static let duplicateLinkMessage = "This link has already been saved."
    public static let upgradeRequiredCode = "upgrade_required"
    public static let aiConsentDeclinedCode = "ai_consent_declined"
    public static let aiConsentDeclinedMessage = "AI is turned off for this account."
    /// A chat reply that ended in `{"error":true}`. Its tools may have run.
    public static let interruptedReplyMessage = "The reply was interrupted. Some changes may already have been made."
    /// Stands in for the server's upgrade message wherever an error is shown
    /// as text.
    public static let unavailableMessage = "This isn't available right now."

    public var status: Int? {
        if case let .server(status, _) = self { return status }
        if case .unauthorized = self { return 401 }
        if case .upgradeRequired = self { return 402 }
        if case .aiConsentDeclined = self { return 403 }
        return nil
    }

    /// Per-field error messages (excluding `message`).
    public var fieldErrors: [String: String] {
        guard case let .server(_, fields) = self else { return [:] }
        return fields.filter { $0.key != "message" }
    }

    /// The error for a specific form field.
    public func field(_ name: String) -> String? {
        fieldErrors[name]
    }

    /// The general `message`, falling back to a human-readable description.
    public var message: String {
        switch self {
        case let .server(status, fields):
            if let m = fields["message"], !m.isEmpty { return m }
            if let first = fields.values.first(where: { !$0.isEmpty }) { return first }
            return "Request failed (\(status))."
        case .unauthorized:
            return "Unauthorized"
        case .upgradeRequired:
            return APIError.unavailableMessage
        case .aiConsentDeclined:
            return APIError.aiConsentDeclinedMessage
        case let .network(desc):
            return desc.isEmpty ? "The network connection was lost." : desc
        case let .decoding(desc):
            return "Could not read the server's response. \(desc)"
        case .cancelled:
            return "Cancelled"
        case let .unknown(desc):
            return desc
        }
    }

    /// True when this is a 402 `upgrade_required` response.
    public var isUpgradeRequired: Bool {
        if case .upgradeRequired = self { return true }
        return false
    }

    /// True when this is the "already saved" duplicate-link error.
    public var isDuplicateLink: Bool {
        guard case let .server(status, fields) = self, status == 400 else { return false }
        return fields["url"] == APIError.duplicateLinkMessage || fields["message"] == APIError.duplicateLinkMessage
    }

    public var isNetworkFailure: Bool {
        if case .network = self { return true }
        return false
    }

    /// Builds an `APIError` from a response body and status.
    public static func from(status: Int, data: Data) -> APIError {
        if status == 401 { return .unauthorized }
        var fields: [String: String] = [:]
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in obj {
                if let s = v as? String { fields[k] = s } else { fields[k] = String(describing: v) }
            }
        } else if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            fields["message"] = text
        }
        if status == 402, fields["code"] == APIError.upgradeRequiredCode {
            return .upgradeRequired(feature: fields["feature"], message: fields["message"] ?? "")
        }
        if status == 403, fields["code"] == APIError.aiConsentDeclinedCode { return .aiConsentDeclined }
        if fields.isEmpty {
            fields["message"] = HTTPURLResponse.localizedString(forStatusCode: status).capitalized
        }
        return .server(status: status, fields: fields)
    }
}

extension APIError: LocalizedError {
    public var errorDescription: String? { message }
}
