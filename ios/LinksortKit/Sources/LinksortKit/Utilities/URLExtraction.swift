import Foundation

/// Helpers for finding a saveable `http(s)` URL in shared content.
public enum URLExtraction {
    /// Returns the URL if it is a web URL (`http`/`https`).
    public static func webURL(from url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
            return nil
        }
        return url
    }

    /// Finds the first `http(s)` URL inside free text.
    public static func firstWebURL(in text: String) -> URL? {
        if let direct = webURL(from: URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))) {
            return direct
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            if let url = webURL(from: match.url) { return url }
        }
        return nil
    }

    /// Only `https` favicons are accepted by the extension (mirrors popover.js).
    public static func httpsOnly(_ string: String?) -> String? {
        guard let string, string.lowercased().hasPrefix("https://") else { return nil }
        return string
    }

    /// Basic client-side validation for the "New Link" form.
    public static func isValidLinkInput(_ string: String) -> Bool {
        webURL(from: URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines))) != nil && string.count <= 2048
    }
}
