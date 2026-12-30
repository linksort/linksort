import Foundation
import LinksortKit

/// What Account says about the plan (`PlanSection.jsx`). It describes
/// `user.billing`; whether AI features work is still `User.has(_:)`.
struct PlanSummary: Equatable {
    struct Badge: Equatable {
        var text: String
        var isProblem = false
    }

    var name = PlanSummary.plusName
    var badge: Badge?
    var text: String
    /// About an App Store subscription next to another plan, so that nobody
    /// pays twice without noticing.
    var appStoreNote: String?
    /// Offer "Manage subscription", which opens Apple's own sheet.
    var canManageInAppStore = false
    /// False whenever Apple or the server would refuse.
    var canBuy = false
    var isSandbox = false

    static let plusName = "Linksort Plus"
    static let includes = "It includes the AI assistant, link reviews, auto tags and AI summaries."
    private static let kept = "Your links, notes and existing tags stay."

    /// `nil` when the server has no plans.
    init?(user: User) {
        guard let billing = user.billing, billing.enabled else { return nil }
        let appStore = billing.appStore
        text = ""
        canManageInAppStore = appStore?.isOngoing == true
        isSandbox = appStore?.sandbox == true

        switch billing.status {
        case .grandfathered:
            badge = Badge(text: "Free for early members")
            text = "You signed up early, so Linksort Plus is free for you. \(Self.includes)"
        case .active, .trialing:
            let date = billing.currentPeriodEnd.map(Self.format)
            if billing.cancelAtPeriodEnd {
                badge = Badge(text: "Ends soon")
                text = (date.map { "Ends on \($0)." } ?? "Ends after the current period.") + " \(Self.kept)"
            } else {
                badge = Badge(text: billing.status == .trialing ? "Trial" : "Active")
                text = (date.map { "Renews on \($0). " } ?? "") + Self.includes
            }
            text += " " + Self.managedOnTheWeb
        case .pastDue:
            badge = Badge(text: "Payment issue", isProblem: true)
            text = "Your last payment didn't go through\(user.hasPlus ? "" : ", so AI features are paused"). \(Self.managedOnTheWeb)"
        case .none, .canceled, .unknown:
            describe(appStore, of: user)
            return
        }

        guard let appStore, appStore.isOngoing else { return }
        var advice = ""
        if appStore.willBeBilledAgain {
            advice = billing.status == .grandfathered ? " You don't need it and can cancel it." : " Cancel one of them if you don't want to pay for both."
        }
        appStoreNote = "You also have an App Store subscription. \(Self.renewal(of: appStore))\(advice)"
    }

    /// The App Store subscription is the plan, or there is none.
    private mutating func describe(_ appStore: AppStoreBilling?, of user: User) {
        switch appStore?.status {
        case .active? where user.hasPlus:
            let renews = appStore?.autoRenew == true
            badge = Badge(text: renews ? "Active" : "Ends soon")
            text = "Billed through the App Store. \(appStore.map(Self.renewal) ?? "") \(renews ? Self.includes : Self.kept)"
        case .gracePeriod? where user.hasPlus:
            badge = Badge(text: "Payment issue", isProblem: true)
            // No date: the last paid period is already over.
            text = "Apple couldn't charge you and is trying again. You keep Linksort Plus for now. Check your payment method in the App Store."
        case .billingRetry?:
            badge = Badge(text: "Payment issue", isProblem: true)
            text = "Apple couldn't charge you and is trying again\(user.hasPlus ? "" : ", so AI features are paused"). Check your payment method in the App Store."
        default:
            if user.hasPlus, let end = user.billing?.trialEndsAt {
                badge = Badge(text: "Trial")
                text = "Your free trial ends on \(Self.format(end)). \(Self.includes) \(Self.kept)"
                canBuy = !canManageInAppStore
                return
            }
            guard !user.hasPlus else {
                text = Self.includes
                return
            }
            name = "Free"
            switch appStore?.status {
            case .expired?:
                let ended = appStore?.expiresAt
                text = (ended.map { "Your Linksort Plus subscription ended on \(Self.format($0))." } ?? "Your Linksort Plus subscription has ended.") + " \(Self.kept)"
            case .revoked?:
                text = "Your Linksort Plus subscription was refunded. \(Self.kept)"
            default:
                text = "You can save, organize, search and annotate links."
            }
            canBuy = !canManageInAppStore
        }
    }

    private static let managedOnTheWeb = "Billed through linksort.com. You can manage it in your account there."

    private static func renewal(of appStore: AppStoreBilling) -> String {
        switch appStore.status {
        case .gracePeriod, .billingRetry: return "Apple couldn't charge you and is trying again."
        default: break
        }
        let date = appStore.expiresAt.map(format)
        if appStore.autoRenew { return date.map { "Renews on \($0)." } ?? "Renews automatically." }
        return date.map { "Ends on \($0)." } ?? "Ends after the current period."
    }

    private static func format(_ date: Date) -> String {
        date.formatted(date: .long, time: .omitted)
    }
}
