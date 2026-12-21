import Foundation

/// Port of `frontend/src/utils/choices.js`: parses the assistant's trailing
/// ```` ```choices ```` fenced block into clickable options. See the "Clickable
/// Choice Prompts" section of the backend system prompt for the contract.
public enum Choices {
    public static let maxChoices = 5
    public static let minChoices = 2

    public struct Split: Equatable, Sendable {
        /// The message text with the choices block removed.
        public var body: String
        /// 2–5 option strings, or `nil` when there is no valid complete block.
        public var choices: [String]?
        /// True when the text ends in an unterminated fence that could still
        /// become a choices block (i.e. while streaming). The partial block is
        /// stripped from `body` and no choices are returned.
        public var partial: Bool

        public init(body: String, choices: [String]? = nil, partial: Bool = false) {
            self.body = body
            self.choices = choices
            self.partial = partial
        }
    }

    private static let completeBlock = try! NSRegularExpression(
        pattern: "^```choices[ \\t]*\\n([\\s\\S]*?)\\n?```\\s*$"
    )

    /// Splits a trailing ```choices block off of an assistant message.
    public static func split(_ text: String?) -> Split {
        guard let text, !text.isEmpty else { return Split(body: text ?? "") }

        // Complete block anchored to the end of the message; use the last
        // occurrence of the opening fence.
        if let start = text.range(of: "```choices", options: .backwards) {
            let tail = String(text[start.lowerBound...])
            let ns = tail as NSString
            if let m = completeBlock.firstMatch(in: tail, range: NSRange(location: 0, length: ns.length)) {
                let body = trimEnd(String(text[..<start.lowerBound]))
                let lines = ns.substring(with: m.range(at: 1))
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if lines.count < minChoices {
                    return Split(body: body)
                }
                return Split(body: body, choices: Array(lines.prefix(maxChoices)))
            }
        }

        // Partial block while streaming: an odd number of fences means the last
        // one opens an unclosed block. Hide it if its info string is a prefix of
        // "choices"; leave clearly unrelated fences (e.g. ```js) alone.
        let fenceCount = text.components(separatedBy: "```").count - 1
        if fenceCount % 2 == 1, let lastFence = text.range(of: "```", options: .backwards) {
            let rest = text[lastFence.upperBound...]
            let info = (rest.firstIndex(of: "\n").map { rest[..<$0] } ?? rest).trimmingCharacters(in: .whitespaces)
            if "choices".hasPrefix(info) {
                return Split(body: trimEnd(String(text[..<lastFence.lowerBound])), partial: true)
            }
        }

        return Split(body: text)
    }

    private static func trimEnd(_ s: String) -> String {
        var sub = Substring(s)
        while let last = sub.last, last.isWhitespace || last.isNewline { sub.removeLast() }
        return String(sub)
    }
}
