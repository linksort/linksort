import Foundation

/// Feature entitlements returned on `User.features`. When `features` is omitted
/// by an older server, `User` defaults to `.all`; when the object is present,
/// any missing key defaults to `false`.
public struct UserFeatures: Codable, Equatable, Sendable {
    public var assistant: Bool
    public var autoTags: Bool
    public var summaries: Bool

    public static let all = UserFeatures(assistant: true, autoTags: true, summaries: true)
    public static let none = UserFeatures(assistant: false, autoTags: false, summaries: false)

    public init(assistant: Bool = true, autoTags: Bool = true, summaries: Bool = true) {
        self.assistant = assistant
        self.autoTags = autoTags
        self.summaries = summaries
    }

    enum CodingKeys: String, CodingKey {
        case assistant, autoTags, summaries
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assistant = try c.decodeIfPresent(Bool.self, forKey: .assistant) ?? false
        autoTags = try c.decodeIfPresent(Bool.self, forKey: .autoTags) ?? false
        summaries = try c.decodeIfPresent(Bool.self, forKey: .summaries) ?? false
    }
}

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
    /// The account's current plan as the server reports it: `"free"` or
    /// `"plus"`. The server has already accounted for early members who have
    /// Plus at no charge, trials, late payments and cancelled subscriptions
    /// (`billing/entitlements.go`). `"plus"` when the field is absent, as it
    /// is from a server without billing.
    public var plan: String
    /// Feature entitlements. Defaults to `.all` when omitted by older servers.
    public var features: UserFeatures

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
        lastLinkReviewAt: Date? = nil,
        plan: String = User.plusPlan,
        features: UserFeatures = .all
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
        self.plan = plan
        self.features = features
    }

    enum CodingKeys: String, CodingKey {
        case id, email, firstName, lastName, createdAt, updatedAt, token
        case hasSeenWelcomeTour, folderTree, tagTree, userTags, lastLinkReviewAt
        case plan, features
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
        // Lenient: a missing, null or unreadable value is treated as absent.
        plan = (try? c.decodeIfPresent(String.self, forKey: .plan)) ?? User.plusPlan
        features = (try? c.decodeIfPresent(UserFeatures.self, forKey: .features)) ?? .all
    }

    // MARK: - Who may use the app

    public static let freePlan = "free"
    public static let plusPlan = "plus"

    /// Shown on the sign-in screen (and in the Safari extension's own sign-in
    /// form, `SafariExtension/Resources/options.js`) to an account that is
    /// turned away. It says nothing about buying: the app sells nothing.
    public static let plusRequiredMessage = "This app is for Linksort Plus members. This account doesn't have Linksort Plus."

    /// The one rule for who may use the app in this release: every account
    /// except one the server says is on the free plan. Only `plan` decides,
    /// never the billing status, dates or individual features, and an absent
    /// or unfamiliar value lets the account in, so an older server or a plan
    /// added later never locks anyone out.
    public var canUseApp: Bool { plan != User.freePlan }

    /// Personal tags sorted alphabetically for stable display.
    public var sortedUserTags: [String] {
        userTags.keys.sorted()
    }
}
