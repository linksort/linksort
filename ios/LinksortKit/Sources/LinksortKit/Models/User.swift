import Foundation

/// The authenticated Linksort user. Returned by most mutations so that the
/// client can refresh the folder tree, auto-tag tree and personal tag counts.
public struct User: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var email: String
    public var firstName: String
    public var lastName: String
    public var createdAt: Date
    public var updatedAt: Date
    /// Bearer token / API key. Never expires; rotated on password change.
    public var token: String
    public var hasSeenWelcomeTour: Bool
    public var folderTree: Folder
    public var tagTree: TagNode
    /// Personal tag -> number of links carrying it.
    public var userTags: [String: Int]
    /// Server-managed timestamp of the last automatic link review (zero/nil if never).
    public var lastLinkReviewAt: Date?

    public init(
        id: String,
        email: String,
        firstName: String,
        lastName: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        token: String,
        hasSeenWelcomeTour: Bool = false,
        folderTree: Folder = .root,
        tagTree: TagNode = .root,
        userTags: [String: Int] = [:],
        lastLinkReviewAt: Date? = nil
    ) {
        self.id = id
        self.email = email
        self.firstName = firstName
        self.lastName = lastName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.token = token
        self.hasSeenWelcomeTour = hasSeenWelcomeTour
        self.folderTree = folderTree
        self.tagTree = tagTree
        self.userTags = userTags
        self.lastLinkReviewAt = lastLinkReviewAt
    }

    enum CodingKeys: String, CodingKey {
        case id, email, firstName, lastName, createdAt, updatedAt, token
        case hasSeenWelcomeTour, folderTree, tagTree, userTags, lastLinkReviewAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        firstName = try c.decodeIfPresent(String.self, forKey: .firstName) ?? ""
        lastName = try c.decodeIfPresent(String.self, forKey: .lastName) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
        hasSeenWelcomeTour = try c.decodeIfPresent(Bool.self, forKey: .hasSeenWelcomeTour) ?? false
        folderTree = try c.decodeIfPresent(Folder.self, forKey: .folderTree) ?? .root
        tagTree = try c.decodeIfPresent(TagNode.self, forKey: .tagTree) ?? .root
        userTags = try c.decodeIfPresent([String: Int].self, forKey: .userTags) ?? [:]
        // Go's zero time ("0001-01-01T00:00:00Z") means "never".
        if let d = try? c.decodeIfPresent(Date.self, forKey: .lastLinkReviewAt), d.timeIntervalSince1970 > 0 {
            lastLinkReviewAt = d
        } else {
            lastLinkReviewAt = nil
        }
    }

    /// Personal tags sorted alphabetically for stable display.
    public var sortedUserTags: [String] {
        userTags.keys.sorted()
    }
}
