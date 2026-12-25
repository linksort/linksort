import Foundation

// MARK: - Auth

public struct SignInRequest: Encodable, Sendable {
    public var email: String
    public var password: String
    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }
}

public struct SignUpRequest: Encodable, Sendable {
    public var email: String
    public var firstName: String
    public var lastName: String
    public var password: String
    public init(email: String, firstName: String, lastName: String, password: String) {
        self.email = email
        self.firstName = firstName
        self.lastName = lastName
        self.password = password
    }
}

public struct ForgotPasswordRequest: Encodable, Sendable {
    public var email: String
    public init(email: String) { self.email = email }
}

// MARK: - Users

/// `PUT /api/users/ai-consent`.
public struct AIConsentRequest: Encodable, Sendable, Equatable {
    public var allowed: Bool
    public init(allowed: Bool) { self.allowed = allowed }
}

/// `PATCH /api/users`. Only non-nil fields are sent.
public struct UpdateUserRequest: Encodable, Sendable, Equatable {
    public var email: String?
    public var firstName: String?
    public var lastName: String?
    public var hasSeenWelcomeTour: Bool?

    public init(email: String? = nil, firstName: String? = nil, lastName: String? = nil, hasSeenWelcomeTour: Bool? = nil) {
        self.email = email
        self.firstName = firstName
        self.lastName = lastName
        self.hasSeenWelcomeTour = hasSeenWelcomeTour
    }

    enum CodingKeys: String, CodingKey { case email, firstName, lastName, hasSeenWelcomeTour }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(email, forKey: .email)
        try c.encodeIfPresent(firstName, forKey: .firstName)
        try c.encodeIfPresent(lastName, forKey: .lastName)
        try c.encodeIfPresent(hasSeenWelcomeTour, forKey: .hasSeenWelcomeTour)
    }
}

// MARK: - Links

/// `POST /api/links`. Only `url` is required; empty optional strings are omitted.
public struct CreateLinkRequest: Encodable, Sendable, Equatable {
    public var url: String
    public var title: String?
    public var favicon: String?
    public var description: String?
    public var image: String?
    public var site: String?
    public var corpus: String?
    /// Whether the server may send the page to an AI service for auto tags.
    /// Off unless the account has said yes (`User.allowsAI`): the server takes
    /// no answer for a yes, so a save has to say `noAI`.
    public var allowsAI: Bool

    public init(url: String, title: String? = nil, favicon: String? = nil, description: String? = nil, image: String? = nil, site: String? = nil, corpus: String? = nil, allowsAI: Bool = false) {
        self.url = url
        self.title = title
        self.favicon = favicon
        self.description = description
        self.image = image
        self.site = site
        self.corpus = corpus
        self.allowsAI = allowsAI
    }

    enum CodingKeys: String, CodingKey { case url, title, favicon, description, image, site, corpus, noAI }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        func put(_ v: String?, _ k: CodingKeys) throws {
            if let v, !v.isEmpty { try c.encode(v, forKey: k) }
        }
        try put(title, .title)
        try put(favicon, .favicon)
        try put(description, .description)
        try put(image, .image)
        try put(site, .site)
        try put(corpus, .corpus)
        if !allowsAI { try c.encode(true, forKey: .noAI) }
    }
}

/// `PATCH /api/links/{id}`. Only non-nil fields are sent.
public struct UpdateLinkRequest: Encodable, Sendable, Equatable {
    public var title: String?
    public var url: String?
    public var favicon: String?
    public var image: String?
    public var site: String?
    public var description: String?
    public var isFavorite: Bool?
    public var folderId: String?
    public var annotation: String?
    public var userTags: [String]?

    public init(
        title: String? = nil,
        url: String? = nil,
        favicon: String? = nil,
        image: String? = nil,
        site: String? = nil,
        description: String? = nil,
        isFavorite: Bool? = nil,
        folderId: String? = nil,
        annotation: String? = nil,
        userTags: [String]? = nil
    ) {
        self.title = title
        self.url = url
        self.favicon = favicon
        self.image = image
        self.site = site
        self.description = description
        self.isFavorite = isFavorite
        self.folderId = folderId
        self.annotation = annotation
        self.userTags = userTags
    }

    enum CodingKeys: String, CodingKey {
        case title, url, favicon, image, site, description, isFavorite, folderId, annotation, userTags
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(favicon, forKey: .favicon)
        try c.encodeIfPresent(image, forKey: .image)
        try c.encodeIfPresent(site, forKey: .site)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(isFavorite, forKey: .isFavorite)
        try c.encodeIfPresent(folderId, forKey: .folderId)
        try c.encodeIfPresent(annotation, forKey: .annotation)
        try c.encodeIfPresent(userTags, forKey: .userTags)
    }
}

// MARK: - Highlights

/// `POST /api/links/{id}/highlights`. Only `exact` is required by the server;
/// the rest is sent explicitly (empty strings / zeros) like `hooks/highlights.js`.
public struct CreateHighlightRequest: Encodable, Sendable, Equatable {
    public var exact: String
    public var prefix: String
    public var suffix: String
    public var start: Int
    public var end: Int
    public var note: String

    public init(exact: String, prefix: String = "", suffix: String = "", start: Int = 0, end: Int = 0, note: String = "") {
        self.exact = exact
        self.prefix = prefix
        self.suffix = suffix
        self.start = start
        self.end = end
        self.note = note
    }

    public init(quote: HighlightQuote, note: String = "") {
        self.init(exact: quote.exact, prefix: quote.prefix, suffix: quote.suffix, start: quote.start, end: quote.end, note: note)
    }
}

/// `PATCH /api/links/{id}/highlights/{highlightId}`: replaces the note.
public struct UpdateHighlightRequest: Encodable, Sendable, Equatable {
    public var note: String
    public init(note: String) { self.note = note }
}

// MARK: - Folders

public struct CreateFolderRequest: Encodable, Sendable, Equatable {
    public var name: String
    public var parentId: String?

    public init(name: String, parentId: String? = nil) {
        self.name = name
        self.parentId = parentId
    }

    enum CodingKeys: String, CodingKey { case name, parentId }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        if let parentId, !parentId.isEmpty, parentId != Folder.rootID {
            try c.encode(parentId, forKey: .parentId)
        }
    }
}

/// `PATCH /api/folders/{id}`. `name` is always required by the server.
public struct UpdateFolderRequest: Encodable, Sendable, Equatable {
    public var name: String
    public var parentId: String?

    public init(name: String, parentId: String? = nil) {
        self.name = name
        self.parentId = parentId
    }

    enum CodingKeys: String, CodingKey { case name, parentId }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(parentId, forKey: .parentId)
    }
}

// MARK: - Conversations

/// `PUT /api/conversations/{id}/converse`. Either a typed `message` or a
/// `trigger` that starts a synthetic turn server-side (`"link_review"`, only
/// valid as the first turn of a `link_review` conversation).
public struct ConverseRequest: Encodable, Sendable, Equatable {
    public static let linkReviewTrigger = "link_review"

    public var message: String?
    public var trigger: String?
    public var pageContext: PageContext?

    public init(message: String, pageContext: PageContext? = nil) {
        self.message = message
        self.trigger = nil
        self.pageContext = pageContext
    }

    public init(trigger: String, pageContext: PageContext? = nil) {
        self.message = nil
        self.trigger = trigger
        self.pageContext = pageContext
    }

    enum CodingKeys: String, CodingKey { case message, trigger, pageContext }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let trigger {
            try c.encode(trigger, forKey: .trigger)
        } else {
            try c.encode(message ?? "", forKey: .message)
        }
        try c.encodeIfPresent(pageContext, forKey: .pageContext)
    }
}

// MARK: - Response envelopes

public struct UserEnvelope: Decodable, Sendable { public var user: User }
public struct LinkEnvelope: Decodable, Sendable { public var link: Link }
public struct LinkAndUserEnvelope: Decodable, Sendable {
    public var link: Link
    public var user: User?
}
public struct LinksEnvelope: Decodable, Sendable { public var links: [Link] }
public struct ConversationEnvelope: Decodable, Sendable { public var conversation: Conversation }
public struct ConversationsEnvelope: Decodable, Sendable { public var conversations: [Conversation] }
public struct ImportPocketResponse: Decodable, Sendable, Equatable { public var imported: Int }
