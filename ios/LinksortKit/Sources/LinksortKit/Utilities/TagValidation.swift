import Foundation

/// Personal tag rules. Tags must match `^[a-z0-9]+(-[a-z0-9]+)*$` and be at most
/// 64 characters; the API rejects anything else with "Invalid tag.".
public enum TagValidation {
    public static let maxLength = 64
    public static let pattern = "^[a-z0-9]+(-[a-z0-9]+)*$"

    private static let regex = try! NSRegularExpression(pattern: pattern)

    public static func isValid(_ tag: String) -> Bool {
        guard !tag.isEmpty, tag.count <= maxLength else { return false }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        return regex.firstMatch(in: tag, options: [], range: range) != nil
    }

    /// Filters input to the allowed character set (`[a-z0-9-]`), like the web
    /// `TagEditor` does while typing. Uppercase letters are lowercased first so
    /// autocapitalizing keyboards don't eat input.
    public static func sanitizeInput(_ raw: String) -> String {
        String(raw.lowercased().filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-" })
    }
}
