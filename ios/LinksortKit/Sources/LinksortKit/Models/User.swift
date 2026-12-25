import Foundation

/// The parts of Linksort that come with Linksort Plus (`model.Feature`).
public enum UserFeature: CaseIterable, Sendable {
    case assistant, autoTags, summaries
}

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

/// The account's answer about AI (`model.AIConsent`). It applies on every
/// client.
public struct AIConsent: Codable, Equatable, Sendable {
    public var allowed: Bool
    public var answeredAt: Date?

    public init(allowed: Bool, answeredAt: Date? = nil) {
        self.allowed = allowed
        self.answeredAt = answeredAt
    }
}

/// Whether the app may ask the server for an AI feature.
public enum AIAccess: Equatable, Sendable {
    /// The account doesn't include the feature.
    case needsPlus
    /// It does, but nobody has answered whether AI may be used. The server
    /// would go ahead; the apps for iPhone and iPad ask first.
    case unanswered
    case declined
    case allowed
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
    /// The answer about AI, or `nil` until there is one.
    public var aiConsent: AIConsent?
    /// What the account pays, for describing the plan only.
    public var billing: Billing?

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
        features: UserFeatures = .all,
        aiConsent: AIConsent? = nil,
        billing: Billing? = nil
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
        self.aiConsent = aiConsent
        self.billing = billing
    }

    enum CodingKeys: String, CodingKey {
        case id, email, firstName, lastName, createdAt, updatedAt, token
        case hasSeenWelcomeTour, folderTree, tagTree, userTags, lastLinkReviewAt
        case plan, features, aiConsent, billing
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
        aiConsent = try? c.decodeIfPresent(AIConsent.self, forKey: .aiConsent)
        billing = try? c.decodeIfPresent(Billing.self, forKey: .billing)
    }

    // MARK: - Features

    public static let plusPlan = "plus"

    /// Whether the account includes `feature` (`hasFeature` in
    /// `utils/billing.js`). This is the only check for what an account can do:
    /// never decide from `plan`. A server with billing off reports every
    /// feature as on, and one too old to report features counts as the same.
    public func has(_ feature: UserFeature) -> Bool {
        switch feature {
        case .assistant: return features.assistant
        case .autoTags: return features.autoTags
        case .summaries: return features.summaries
        }
    }

    /// Whether the account includes any of the features of Linksort Plus.
    public var hasPlus: Bool { UserFeature.allCases.contains(where: has) }

    /// Whether the account has agreed to its data going to the AI services.
    public var allowsAI: Bool { aiConsent?.allowed == true }

    /// Whether `feature` may be asked for. The plan comes first, so an account
    /// without the feature is never asked about AI.
    public func access(to feature: UserFeature) -> AIAccess {
        guard has(feature) else { return .needsPlus }
        guard let aiConsent else { return .unanswered }
        return aiConsent.allowed ? .allowed : .declined
    }

    /// This user with whichever answer about AI is newer, its own or the one
    /// in `known`. Responses can arrive out of order, so one read before the
    /// answer was saved must not undo it. An answer is never withdrawn, only
    /// changed, so a missing one is always older.
    public func keepingNewestAIConsent(from known: User?) -> User {
        guard let known, known.id == id, let answer = known.aiConsent else { return self }
        if let aiConsent, aiConsent.answeredAt ?? .distantPast >= answer.answeredAt ?? .distantPast { return self }
        var user = self
        user.aiConsent = answer
        return user
    }

    /// This user, or `known` if the server saved that one later. Every response
    /// has the whole user, so one read before a folder, a tag or the profile
    /// changed must not undo the change when it arrives after it.
    public func keepingNewest(from known: User?) -> User {
        guard let known, known.id == id else { return self }
        // The answer to a change has the full date, and later reads have it cut
        // to a millisecond. That doesn't make them older.
        let isOlder = known.updatedAt.timeIntervalSince(updatedAt) > 0.002
        return isOlder ? known.keepingNewestAIConsent(from: self) : keepingNewestAIConsent(from: known)
    }

    /// The account includes an AI feature and hasn't answered yet.
    public var needsAIConsent: Bool {
        aiConsent == nil && hasPlus
    }

    /// Personal tags sorted alphabetically for stable display.
    public var sortedUserTags: [String] {
        userTags.keys.sorted()
    }
}
