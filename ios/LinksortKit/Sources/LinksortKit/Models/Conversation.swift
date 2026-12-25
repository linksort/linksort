import Foundation

public struct Conversation: Codable, Equatable, Sendable, Identifiable {
    /// `Conversation.kind` for conversations started automatically to review the
    /// links a user saved since their last visit.
    public static let kindLinkReview = "link_review"

    public var id: String
    public var userId: String
    public var createdAt: Date
    public var updatedAt: Date
    public var length: Int
    public var messages: [Message]
    /// `"link_review"` for automatic reviews; empty otherwise.
    public var kind: String

    public init(
        id: String,
        userId: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        length: Int = 0,
        messages: [Message] = [],
        kind: String = ""
    ) {
        self.id = id
        self.userId = userId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.length = length
        self.messages = messages
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey { case id, userId, createdAt, updatedAt, length, messages, kind }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        length = try c.decodeIfPresent(Int.self, forKey: .length) ?? 0
        messages = try c.decodeIfPresent([Message].self, forKey: .messages) ?? []
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
    }
}

public enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
}

public enum ToolUseType: String, Codable, Sendable {
    case request
    case response
}

public enum ToolUseStatus: String, Codable, Sendable, Equatable {
    case pending
    case success
    case error
}

/// One half of a tool-use pair (request or response) as persisted by the server.
public struct ToolUse: Codable, Equatable, Sendable, Identifiable {
    public struct Request: Codable, Equatable, Sendable {
        public var text: String?
        public init(text: String? = nil) { self.text = text }
    }

    public struct Response: Codable, Equatable, Sendable {
        public var status: String?
        public var text: String?
        public init(status: String? = nil, text: String? = nil) {
            self.status = status
            self.text = text
        }
    }

    public var id: String
    public var name: String
    public var type: ToolUseType
    public var request: Request?
    public var response: Response?

    public init(id: String, name: String, type: ToolUseType, request: Request? = nil, response: Response? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.request = request
        self.response = response
    }

    enum CodingKeys: String, CodingKey { case id, name, type, request, response }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        type = try c.decodeIfPresent(ToolUseType.self, forKey: .type) ?? .request
        request = try c.decodeIfPresent(Request.self, forKey: .request)
        response = try c.decodeIfPresent(Response.self, forKey: .response)
    }

    /// Final status implied by a response half; `.success` when unspecified.
    public var responseStatus: ToolUseStatus {
        ToolUseStatus(rawValue: response?.status ?? "") ?? .success
    }
}

/// Context sent along with chat messages so the assistant knows what the user is
/// looking at. `route` mirrors the web app's path; `query` the active filters.
public struct PageContext: Codable, Equatable, Sendable {
    public var route: String
    public var query: [String: String]

    public init(route: String, query: [String: String] = [:]) {
        self.route = route
        self.query = query
    }
}

public struct Message: Codable, Equatable, Sendable, Identifiable {
    /// `Message.kind` of the synthetic user message that kicks off a link
    /// review. Sent to the model but hidden in the UI.
    public static let kindLinkReviewTrigger = "link_review_trigger"

    public var id: String
    public var sequenceNumber: Int
    public var createdAt: Date
    public var role: MessageRole
    public var text: String?
    public var isToolUse: Bool
    public var toolUse: [ToolUse]?
    public var pageContext: PageContext?
    /// Empty for ordinary messages; see `kindLinkReviewTrigger`.
    public var kind: String

    public init(
        id: String,
        sequenceNumber: Int = -1,
        createdAt: Date = Date(),
        role: MessageRole,
        text: String? = nil,
        isToolUse: Bool = false,
        toolUse: [ToolUse]? = nil,
        pageContext: PageContext? = nil,
        kind: String = ""
    ) {
        self.id = id
        self.sequenceNumber = sequenceNumber
        self.createdAt = createdAt
        self.role = role
        self.text = text
        self.isToolUse = isToolUse
        self.toolUse = toolUse
        self.pageContext = pageContext
        self.kind = kind
    }

    /// Synthetic messages (e.g. the link review trigger) are not rendered.
    public var isHidden: Bool { kind == Message.kindLinkReviewTrigger }

    enum CodingKeys: String, CodingKey {
        case id, sequenceNumber, createdAt, role, text, isToolUse, toolUse, pageContext, kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        sequenceNumber = try c.decodeIfPresent(Int.self, forKey: .sequenceNumber) ?? -1
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        role = try c.decodeIfPresent(MessageRole.self, forKey: .role) ?? .assistant
        text = try c.decodeIfPresent(String.self, forKey: .text)
        isToolUse = try c.decodeIfPresent(Bool.self, forKey: .isToolUse) ?? false
        toolUse = try c.decodeIfPresent([ToolUse].self, forKey: .toolUse)
        // pageContext.query may contain non-string values server-side; decode leniently.
        pageContext = try? c.decodeIfPresent(PageContext.self, forKey: .pageContext)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
    }
}

/// `POST /api/conversations/review` (201). `nil` from the client means 204: no
/// review is due.
public struct LinkReview: Decodable, Equatable, Sendable {
    public var conversation: Conversation
    public var newLinkCount: Int

    public init(conversation: Conversation, newLinkCount: Int) {
        self.conversation = conversation
        self.newLinkCount = newLinkCount
    }
}

// MARK: - Streaming events

public struct ToolUseDelta: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var type: ToolUseType
    public var status: String?

    public init(id: String, name: String, type: ToolUseType, status: String? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.status = status
    }

    public var resolvedStatus: ToolUseStatus {
        ToolUseStatus(rawValue: status ?? "") ?? .pending
    }
}

/// One newline-delimited JSON event from `PUT /conversations/{id}/converse`.
public struct ConverseEvent: Codable, Equatable, Sendable {
    public var textDelta: String?
    public var toolUseDelta: ToolUseDelta?
    /// `true` on the last line of a reply that failed halfway. The status is
    /// already 200 by then.
    public var error: Bool?

    public init(textDelta: String? = nil, toolUseDelta: ToolUseDelta? = nil, error: Bool? = nil) {
        self.textDelta = textDelta
        self.toolUseDelta = toolUseDelta
        self.error = error
    }
}

/// Assistant tool names surfaced in the UI and used for cache invalidation.
public enum AssistantTool: String, Sendable, CaseIterable {
    case getLinks = "get_links"
    case getLink = "get_link"
    case createFolder = "create_folder"
    case deleteFolder = "delete_folder"
    case renameFolder = "rename_folder"
    case addLinkToFolder = "add_link_to_folder"
    case removeLinkFromFolder = "remove_link_from_folder"
    case summarizeLink = "summarize_link"

    /// Tools whose success should trigger a refetch of `GET /api/users`.
    public static let userInvalidating: Set<String> = [
        createFolder, deleteFolder, renameFolder, addLinkToFolder, removeLinkFromFolder,
    ].map(\.rawValue).reduce(into: Set<String>()) { $0.insert($1) }

    /// Tools whose success should trigger a refetch of link lists and details.
    public static let linksInvalidating: Set<String> = [
        addLinkToFolder, removeLinkFromFolder, summarizeLink,
    ].map(\.rawValue).reduce(into: Set<String>()) { $0.insert($1) }
}
