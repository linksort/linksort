import Foundation

/// The intro message shown when a conversation is empty (`MessageList.jsx`).
public let chatIntroMessage = """
Hello! I'm your friendly Linksort AI assistant, designed to help you efficiently manage and learn about your saved web links. Think of me as your personal digital librarian and organizational companion.

My core purpose is to help you:
- Keep your links neatly organized. I can create, update, and delete folders and move links into fitting locations.
- Discover insights from your saved content. I can summarize, compare, and analyze your links.
- Easily navigate and understand your collection.
- Explain Linksort's features and how to use them.

To get started, you might try asking me to:
- Summarize your most recently saved links.
- Answer questions about articles and their content.
- Organize your recently saved links into folders.
- Explain my other features.
- Or just say hi :)

"""

/// The intro while the account hasn't allowed AI.
public let chatIntroMessageUntilAIIsAllowed = """
Once you allow AI, the assistant can organize your links into folders, answer questions about saved articles, and review new links for you.
"""

/// The intro for an account without the assistant (`GATED_INTRO`).
public let chatIntroMessageWithoutAssistant = """
With Linksort Plus, the assistant can help you manage and explore your saved links:

- Organize links into folders and keep your collection tidy.
- Summarize, compare, and answer questions about saved articles.
- Review your recently saved links automatically.

"""

/// A resolved tool-use chip (name + final status).
public struct ToolUseChip: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var status: ToolUseStatus

    public init(id: String, name: String, status: ToolUseStatus) {
        self.id = id
        self.name = name
        self.status = status
    }
}

/// Ordered content inside an assistant bubble.
public enum ChatContent: Equatable, Sendable {
    case text(String)
    case toolUse(ToolUseChip)
}

/// A rendered block inside an assistant message: a run of consecutive tool
/// calls collapses into one activity card (`collapseToolRuns()` in
/// `MessageItem.jsx`).
public enum ChatBlock: Equatable, Sendable {
    case text(String)
    case activity([ToolUseChip])
}

/// Port of `ToolActivity.jsx`: plain-language copy for the assistant's tools.
public enum ToolActivity {
    /// `TOOL_LABELS`: (in progress, done) per tool name.
    public static let labels: [String: (String, String)] = [
        "get_links": ("Looking through your links", "Looked through your links"),
        "get_link": ("Reading a link", "Read a link"),
        "summarize_link": ("Summarizing a link", "Summarized a link"),
        "create_folder": ("Creating a folder", "Created a folder"),
        "rename_folder": ("Renaming a folder", "Renamed a folder"),
        "delete_folder": ("Deleting a folder", "Deleted a folder"),
        "add_link_to_folder": ("Filing a link", "Filed a link"),
        "remove_link_from_folder": ("Taking a link out of a folder", "Took a link out of a folder"),
    ]

    /// `labelFor(name, done)`: a humanized label; unknown tools get their name
    /// with underscores replaced and the first letter capitalized.
    public static func label(for name: String, done: Bool) -> String {
        if let pair = labels[name] { return done ? pair.1 : pair.0 }
        let words = name.replacingOccurrences(of: "_", with: " ")
        guard let first = words.first else { return "" }
        return first.uppercased() + words.dropFirst()
    }

    /// The card's header copy: "Working on it", "Done", "3 steps done",
    /// "One step didn't go through", "2 steps didn't go through".
    public static func title(for chips: [ToolUseChip]) -> String {
        let pending = chips.filter { $0.status == .pending }.count
        let failed = chips.filter { $0.status == .error }.count
        if pending > 0 { return "Working on it" }
        if failed > 0 { return failed == 1 ? "One step didn't go through" : "\(failed) steps didn't go through" }
        return chips.count == 1 ? "Done" : "\(chips.count) steps done"
    }

    public static func isWorking(_ chips: [ToolUseChip]) -> Bool {
        chips.contains { $0.status == .pending }
    }

    public static func hasFailure(_ chips: [ToolUseChip]) -> Bool {
        chips.contains { $0.status == .error }
    }
}

/// A bubble to render: either a user message or a grouped assistant block.
public struct ChatBubble: Equatable, Sendable, Identifiable {
    public var id: String
    public var role: MessageRole
    public var content: [ChatContent]
    public var isStreaming: Bool

    public init(id: String, role: MessageRole, content: [ChatContent], isStreaming: Bool = false) {
        self.id = id
        self.role = role
        self.content = content
        self.isStreaming = isStreaming
    }

    /// Concatenated plain text (used for user bubbles / accessibility).
    public var text: String {
        content.compactMap { if case let .text(t) = $0 { return t } else { return nil } }.joined(separator: "\n")
    }

    /// Content with any trailing ```choices block (complete or partial) stripped
    /// from assistant text items. Mirrors `processedContent` in `MessageItem.jsx`.
    public var displayContent: [ChatContent] {
        guard role == .assistant else { return content }
        return content.map { item in
            if case let .text(t) = item { return .text(Choices.split(t).body) }
            return item
        }
    }

    /// Options of a trailing choices block on the last text item of a finished
    /// assistant bubble; `nil` for user bubbles, streaming bubbles, or when the
    /// block is absent/invalid.
    public var choices: [String]? {
        guard role == .assistant, !isStreaming, case let .text(t)? = content.last else { return nil }
        return Choices.split(t).choices
    }

    /// `displayContent` with runs of consecutive tool uses collapsed into one
    /// activity block, and empty text dropped.
    public var blocks: [ChatBlock] {
        MessageGrouping.collapseToolRuns(displayContent)
    }
}

public enum MessageGrouping {
    /// Port of `collapseToolRuns()` from `MessageItem.jsx`: consecutive tool
    /// uses become one `.activity`, so a message reads text / activity / text
    /// rather than a chip per call. Whitespace-only text is dropped.
    public static func collapseToolRuns(_ content: [ChatContent]) -> [ChatBlock] {
        var out: [ChatBlock] = []
        for item in content {
            switch item {
            case let .toolUse(chip):
                if case let .activity(chips)? = out.last {
                    out[out.count - 1] = .activity(chips + [chip])
                } else {
                    out.append(.activity([chip]))
                }
            case let .text(text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { out.append(.text(trimmed)) }
            }
        }
        return out
    }

    /// Port of `processToolUsePairs()` — resolves request/response pairs into a
    /// final status per tool-use id, preserving first-seen order.
    public static func processToolUsePairs(_ toolUses: [ToolUse]) -> [ToolUseChip] {
        var order: [String] = []
        var map: [String: ToolUseChip] = [:]
        for tu in toolUses {
            if var existing = map[tu.id] {
                if tu.type == .response { existing.status = tu.responseStatus }
                map[tu.id] = existing
            } else {
                order.append(tu.id)
                map[tu.id] = ToolUseChip(
                    id: tu.id,
                    name: tu.name,
                    status: tu.type == .request ? .pending : tu.responseStatus
                )
            }
        }
        return order.compactMap { map[$0] }
    }

    /// Port of `groupMessages()` from `MessageList.jsx`. Consecutive assistant
    /// messages and tool-use records (role "user" + `isToolUse`) are merged into a
    /// single assistant bubble with ordered content. Tool-use requests are
    /// rendered once, with their final status. Hidden synthetic messages (the
    /// link review trigger) are dropped.
    public static func groupMessages(_ messages: [Message]) -> [ChatBubble] {
        let messages = messages.filter { !$0.isHidden }
        var grouped: [ChatBubble] = []
        var current: ChatBubble?
        var currentToolUses: [ToolUse] = []
        // Content including raw tool-use halves, resolved at flush time.
        var pending: [(kind: Int, text: String, toolUse: ToolUse?)] = []

        func flush() {
            guard var bubble = current else { return }
            let chips = processToolUsePairs(currentToolUses)
            let chipsById = Dictionary(uniqueKeysWithValues: chips.map { ($0.id, $0) })
            var content: [ChatContent] = []
            for item in pending {
                if item.kind == 0 {
                    content.append(.text(item.text))
                } else if let tu = item.toolUse, tu.type == .request, let chip = chipsById[tu.id] {
                    content.append(.toolUse(chip))
                }
            }
            bubble.content = content
            grouped.append(bubble)
            current = nil
            currentToolUses = []
            pending = []
        }

        for message in messages {
            if message.role == .user && !message.isToolUse {
                flush()
                grouped.append(ChatBubble(id: message.id, role: .user, content: [.text(message.text ?? "")]))
            } else {
                if current == nil {
                    current = ChatBubble(id: message.id, role: .assistant, content: [])
                }
                if let text = message.text, !text.isEmpty {
                    pending.append((0, text, nil))
                }
                if message.isToolUse, let tus = message.toolUse {
                    for tu in tus {
                        currentToolUses.append(tu)
                        pending.append((1, "", tu))
                    }
                }
            }
        }
        flush()
        return grouped
    }

    /// Port of `convertToMessages()` from `hooks/chat.js`: turns the streamed
    /// content into persisted-looking messages appended to the local cache.
    public static func convertToMessages(_ content: [ChatContent], now: Date = Date()) -> [Message] {
        let stamp = Int(now.timeIntervalSince1970 * 1000)
        return content.enumerated().map { idx, item in
            switch item {
            case let .toolUse(chip):
                return Message(
                    id: "temp-\(stamp)-\(idx)",
                    sequenceNumber: -1,
                    createdAt: now,
                    role: .user,
                    text: nil,
                    isToolUse: true,
                    toolUse: [
                        ToolUse(id: chip.id, name: chip.name, type: .request, request: .init(text: "{}")),
                        ToolUse(id: chip.id, name: chip.name, type: .response, response: .init(status: chip.status.rawValue, text: "{}")),
                    ]
                )
            case let .text(text):
                return Message(
                    id: "temp-\(stamp)-\(idx)",
                    sequenceNumber: -1,
                    createdAt: now,
                    role: .assistant,
                    text: text,
                    isToolUse: false
                )
            }
        }
    }
}

/// Accumulates streamed `ConverseEvent`s into ordered content, mirroring the
/// reducer inside `useConverse()`.
public struct StreamingResponse: Equatable, Sendable {
    public private(set) var content: [ChatContent] = []
    public private(set) var text: String = ""
    private var currentText: String = ""

    public init() {}

    /// Tool names that completed successfully during this turn (for cache
    /// invalidation).
    public private(set) var successfulTools: [String] = []

    public mutating func apply(_ event: ConverseEvent) {
        if let delta = event.textDelta, !delta.isEmpty {
            currentText += delta
            text += delta
            if case .text = content.last {
                content[content.count - 1] = .text(currentText)
            } else {
                content.append(.text(currentText))
            }
        }
        if let delta = event.toolUseDelta {
            let chip = ToolUseChip(id: delta.id, name: delta.name, status: delta.resolvedStatus)
            if let idx = content.firstIndex(where: { if case let .toolUse(c) = $0 { return c.id == delta.id } else { return false } }) {
                content[idx] = .toolUse(chip)
            } else {
                content.append(.toolUse(chip))
            }
            currentText = ""
            if chip.status == .success { successfulTools.append(chip.name) }
        }
    }

    public var isEmpty: Bool { content.isEmpty }
}
