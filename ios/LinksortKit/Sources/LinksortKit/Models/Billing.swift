import Foundation

/// `user.billing`: what the account pays, for describing the plan. What the
/// account can do is `User.has(_:)`, never this. Every field is lenient: an
/// unreadable one counts as absent, and unknown values as `.unknown`.
public struct Billing: Codable, Equatable, Sendable {
    /// Early accounts and subscriptions made on linksort.com.
    public enum Status: String, Codable, Sendable {
        case none, active, trialing, canceled, grandfathered, unknown
        case pastDue = "past_due"
    }

    public var enabled: Bool
    public var status: Status
    public var currentPeriodEnd: Date?
    public var cancelAtPeriodEnd: Bool
    /// When the free trial of a new account ends. Only there while the trial is
    /// what gives the account Linksort Plus, so not once it's paid for.
    public var trialEndsAt: Date?
    /// The latest App Store subscription, also after it has ended.
    public var appStore: AppStoreBilling?

    public init(enabled: Bool = true, status: Status = .none, currentPeriodEnd: Date? = nil, cancelAtPeriodEnd: Bool = false, trialEndsAt: Date? = nil, appStore: AppStoreBilling? = nil) {
        self.enabled = enabled
        self.status = status
        self.currentPeriodEnd = currentPeriodEnd
        self.cancelAtPeriodEnd = cancelAtPeriodEnd
        self.trialEndsAt = trialEndsAt
        self.appStore = appStore
    }

    enum CodingKeys: String, CodingKey {
        case enabled, status, currentPeriodEnd, cancelAtPeriodEnd, trialEndsAt, appStore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        let raw = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? Status.none.rawValue
        status = Status(rawValue: raw) ?? .unknown
        currentPeriodEnd = c.date(forKey: .currentPeriodEnd)
        cancelAtPeriodEnd = (try? c.decodeIfPresent(Bool.self, forKey: .cancelAtPeriodEnd)) ?? false
        trialEndsAt = c.date(forKey: .trialEndsAt)
        appStore = try? c.decodeIfPresent(AppStoreBilling.self, forKey: .appStore)
    }
}

/// `user.billing.appStore`: the subscription bought with StoreKit.
public struct AppStoreBilling: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case active, expired, revoked, unknown
        /// Apple couldn't charge and is trying again: with access, then without.
        case gracePeriod = "grace_period"
        case billingRetry = "billing_retry"
    }

    public var status: Status
    public var autoRenew: Bool
    /// The end of the last paid period. Already past in the grace period.
    public var expiresAt: Date?
    /// Bought in Apple's test environment, where nobody pays.
    public var sandbox: Bool

    public init(status: Status, autoRenew: Bool = false, expiresAt: Date? = nil, sandbox: Bool = false) {
        self.status = status
        self.autoRenew = autoRenew
        self.expiresAt = expiresAt
        self.sandbox = sandbox
    }

    enum CodingKeys: String, CodingKey {
        case status, autoRenew, expiresAt, sandbox
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = Status(rawValue: try c.decode(String.self, forKey: .status)) ?? .unknown
        autoRenew = (try? c.decodeIfPresent(Bool.self, forKey: .autoRenew)) ?? false
        expiresAt = c.date(forKey: .expiresAt)
        sandbox = (try? c.decodeIfPresent(Bool.self, forKey: .sandbox)) ?? false
    }

    /// Apple will charge again unless the subscriber cancels.
    public var willBeBilledAgain: Bool {
        autoRenew && status != .expired && status != .revoked
    }

    /// There is something to manage in Apple's subscription settings.
    public var isOngoing: Bool {
        switch status {
        case .active, .gracePeriod, .billingRetry: return true
        case .expired, .revoked, .unknown: return autoRenew
        }
    }
}

private extension KeyedDecodingContainer {
    /// Go's zero time counts as absent.
    func date(forKey key: Key) -> Date? {
        guard let date = try? decodeIfPresent(Date.self, forKey: key), date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }
}

/// `POST /api/billing/apple/start`: what to buy with StoreKit, and the token
/// that ties the purchase to the account.
public struct AppStorePurchaseStart: Decodable, Equatable, Sendable {
    public var productId: String
    public var appAccountToken: UUID
}

public struct AppStoreTransactionRequest: Encodable, Equatable, Sendable {
    public var signedTransaction: String

    public init(signedTransaction: String) { self.signedTransaction = signedTransaction }
}
