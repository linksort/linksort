import LinksortKit
import UIKit

/// Stands in for StoreKit in the UI tests (`-UITestMock`) and the unit tests.
/// Like StoreKit, it keeps a transaction until it is finished.
@MainActor
final class FakeAppStore: AppStoreClient {
    enum Answer: String {
        case buys, cancels, fails
        /// Ask to Buy. `approve()` is the parent's answer.
        case waits
    }

    var products: [PlusProduct]
    var answer: Answer
    /// Runs while Apple's sheet would be on screen.
    var duringPurchase: (@MainActor () async -> Void)?
    var entitlements: [StoreTransaction] = []
    /// What turns up after asking the App Store again.
    var entitlementsAfterSync: [StoreTransaction] = []

    private(set) var purchases: [(productID: String, accountToken: UUID)] = []
    private(set) var syncCount = 0
    private(set) var finished: [UInt64] = []
    private(set) var unfinished: [StoreTransaction] = []

    let updates: AsyncStream<StoreTransaction>
    private let sendUpdate: AsyncStream<StoreTransaction>.Continuation
    /// Nobody reads `updates` anymore.
    let updatesEnded = Locked(false)
    private var lastID: UInt64 = 0

    init(products: [PlusProduct] = [], answer: Answer = .buys) {
        self.products = products
        self.answer = answer
        let (stream, continuation) = AsyncStream<StoreTransaction>.makeStream()
        updates = stream
        sendUpdate = continuation
        continuation.onTermination = { [updatesEnded] _ in updatesEnded.set(true) }
    }

    /// With `-MockAppStore`, a subscription for $10.00 a year.
    /// `-MockPurchase cancels|fails|waits` changes how buying it goes, and
    /// `-MockHasEntitlement` leaves one to restore. With `-MockPurchaseAlert`
    /// "You're all set" is on screen when the purchase returns, as on a device.
    static func fromLaunchArguments() -> FakeAppStore {
        let args = ProcessInfo.processInfo.arguments
        guard MockServer.sellsPlus else { return FakeAppStore() }
        let answer = args.firstIndex(of: "-MockPurchase").flatMap { i in
            i + 1 < args.count ? Answer(rawValue: args[i + 1]) : nil
        }
        let store = FakeAppStore(products: [PlusProduct(id: MockServer.productID, displayPrice: "$10.00", period: "year")], answer: answer ?? .buys)
        if args.contains("-MockPurchaseAlert") { store.duringPurchase = showAlert }
        if args.contains("-MockHasEntitlement") { store.entitlements = [store.makeTransaction(for: nil)] }
        return store
    }

    private static func showAlert() async {
        guard var top = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController })
            .first else { return }
        while let next = top.presentedViewController { top = next }
        let alert = UIAlertController(title: "You're all set", message: "Your purchase was successful.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        await withCheckedContinuation { shown in top.present(alert, animated: true) { shown.resume() } }
    }

    func product(id: String) async throws -> PlusProduct? { products.first { $0.id == id } }

    func purchase(productID: String, accountToken: UUID) async throws -> PurchaseOutcome {
        purchases.append((productID, accountToken))
        await duringPurchase?()
        switch answer {
        case .buys: return .purchased(addUnfinished(for: accountToken))
        case .waits: return .pending
        case .cancels: return .cancelled
        case .fails: throw URLError(.notConnectedToInternet)
        }
    }

    func unfinishedTransactions() async -> [StoreTransaction] { unfinished }
    func currentEntitlements() async -> [StoreTransaction] { entitlements }

    func sync() async throws -> Bool {
        syncCount += 1
        entitlements += entitlementsAfterSync
        return true
    }

    /// The parent says yes to the last purchase.
    func approve() {
        guard let last = purchases.last else { return }
        sendUpdate.yield(addUnfinished(for: last.accountToken))
    }

    /// A renewal, or a purchase made on another device.
    func deliver(for accountToken: UUID?, isCurrent: Bool = true) {
        sendUpdate.yield(addUnfinished(for: accountToken, isCurrent: isCurrent))
    }

    /// StoreKit reports a transaction again, newly signed, when it has expired
    /// or was renewed.
    func reportAgain(_ id: UInt64, for accountToken: UUID?, isCurrent: Bool = true) {
        sendUpdate.yield(StoreTransaction(id: id, accountToken: accountToken, isCurrent: isCurrent, signed: "signed-\(id)-again") { [weak self] in
            await self?.finish(id)
        })
    }

    @discardableResult
    func addUnfinished(for accountToken: UUID?, isCurrent: Bool = true) -> StoreTransaction {
        let transaction = makeTransaction(for: accountToken, isCurrent: isCurrent)
        // It may have been reported, and finished, before the purchase returns.
        if !finished.contains(transaction.id) { unfinished.append(transaction) }
        return transaction
    }

    func makeTransaction(for accountToken: UUID?, isCurrent: Bool = true) -> StoreTransaction {
        lastID += 1
        let id = lastID
        return StoreTransaction(id: id, accountToken: accountToken, isCurrent: isCurrent, signed: "signed-\(id)") { [weak self] in
            await self?.finish(id)
        }
    }

    private func finish(_ id: UInt64) {
        finished.append(id)
        unfinished.removeAll { $0.id == id }
    }
}
