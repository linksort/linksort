import StoreKit
import UIKit

/// The subscription as the App Store describes it.
struct PlusProduct: Equatable, Sendable {
    let id: String
    /// Formatted by StoreKit for the storefront. The app never writes a price
    /// of its own.
    let displayPrice: String
    /// "year", or "3 months" for longer periods.
    let period: String
}

/// A transaction that StoreKit has verified on the device.
struct StoreTransaction: Sendable {
    let id: UInt64
    /// The Linksort account it was bought for.
    let accountToken: UUID?
    /// Neither expired nor refunded.
    let isCurrent: Bool
    /// What the server checks.
    let signed: String
    /// Until this is called StoreKit delivers the transaction again.
    let finish: @Sendable () async -> Void
}

enum PurchaseOutcome {
    case purchased(StoreTransaction)
    /// Ask to Buy: a parent has to approve. The result comes in `updates`.
    case pending
    case cancelled
    case unverified
}

/// What `PlusPurchases` needs from StoreKit, so tests can stand in for it.
@MainActor
protocol AppStoreClient: AnyObject {
    /// `nil` when the App Store doesn't offer it.
    func product(id: String) async throws -> PlusProduct?
    func purchase(productID: String, accountToken: UUID) async throws -> PurchaseOutcome
    func unfinishedTransactions() async -> [StoreTransaction]
    func currentEntitlements() async -> [StoreTransaction]
    /// Asks the App Store again, which may ask for the Apple Account password:
    /// only after a tap. False if that was cancelled.
    func sync() async throws -> Bool
    var updates: AsyncStream<StoreTransaction> { get }
}

@MainActor
final class StoreKitClient: AppStoreClient {
    private var products: [String: Product] = [:]

    func product(id: String) async throws -> PlusProduct? {
        guard let product = try await Product.products(for: [id]).first,
              let period = product.subscription?.subscriptionPeriod else { return nil }
        products[id] = product
        return PlusProduct(id: product.id, displayPrice: product.displayPrice, period: Self.text(for: period))
    }

    func purchase(productID: String, accountToken: UUID) async throws -> PurchaseOutcome {
        guard let product = products[productID] else { throw StoreKitError.notAvailableInStorefront }
        let options: Set<Product.PurchaseOption> = [.appAccountToken(accountToken)]
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        do {
            let result: Product.PurchaseResult
            if let scene {
                result = try await product.purchase(confirmIn: scene, options: options)
            } else {
                result = try await product.purchase(options: options)
            }
            switch result {
            case let .success(verification):
                return Self.transaction(verification).map(PurchaseOutcome.purchased) ?? .unverified
            case .pending: return .pending
            case .userCancelled: return .cancelled
            @unknown default: return .cancelled
            }
        } catch StoreKitError.userCancelled {
            return .cancelled
        }
    }

    func unfinishedTransactions() async -> [StoreTransaction] {
        var found: [StoreTransaction] = []
        for await result in StoreKit.Transaction.unfinished {
            if let transaction = Self.transaction(result) { found.append(transaction) }
        }
        return found
    }

    func currentEntitlements() async -> [StoreTransaction] {
        var found: [StoreTransaction] = []
        for await result in StoreKit.Transaction.currentEntitlements {
            if let transaction = Self.transaction(result) { found.append(transaction) }
        }
        return found
    }

    func sync() async throws -> Bool {
        do {
            try await AppStore.sync()
            return true
        } catch StoreKitError.userCancelled {
            return false
        }
    }

    var updates: AsyncStream<StoreTransaction> {
        AsyncStream { continuation in
            let task = Task.detached {
                for await result in StoreKit.Transaction.updates {
                    if let transaction = Self.transaction(result) { continuation.yield(transaction) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated private static func transaction(_ result: VerificationResult<StoreKit.Transaction>) -> StoreTransaction? {
        guard case let .verified(transaction) = result else { return nil }
        let isCurrent = transaction.revocationDate == nil && transaction.expirationDate.map { $0 > Date() } ?? true
        return StoreTransaction(id: transaction.id, accountToken: transaction.appAccountToken, isCurrent: isCurrent, signed: result.jwsRepresentation) {
            await transaction.finish()
        }
    }

    private static func text(for period: Product.SubscriptionPeriod) -> String {
        let unit: String
        switch period.unit {
        case .day: unit = "day"
        case .week: unit = "week"
        case .month: unit = "month"
        case .year: unit = "year"
        @unknown default: unit = "period"
        }
        return period.value == 1 ? unit : "\(period.value) \(unit)s"
    }
}
