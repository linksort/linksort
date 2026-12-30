import Foundation
import LinksortKit

/// Buying and restoring Linksort Plus. A purchase goes: ask the server what to
/// buy, buy it with StoreKit, hand the signed transaction to the server, and
/// finish it once the server has accepted it. Until then StoreKit keeps it, so
/// a payment can't get lost.
///
/// An Apple Account can be shared by several Linksort accounts. Transactions
/// that turn up by themselves are only handed over for the account they were
/// bought for. Moving a subscription takes a tap on "Restore purchases".
@MainActor
@Observable
final class PlusPurchases {
    enum Phase: Equatable {
        case idle
        case buying
        case restoring
        /// Trying again to have a payment confirmed, after a tap.
        case confirming
        case failed(String)
    }

    /// Whether the server sells through the App Store. Asked once per session,
    /// and again on return to the app when there was no clear answer.
    private enum OfferCheck {
        case notAsked, asking, answered
        case off
        case failed
        /// The account has a plan (409).
        case hasPlan
        /// It has, and the user couldn't be loaded again.
        case hasUnknownPlan
    }

    private enum Start {
        case ready(PlusProduct, accountToken: UUID)
        case off, hasPlan, failed
    }

    private enum Delivery {
        case accepted
        case refused(String)
        /// No clear answer. Try again later.
        case unconfirmed
        /// The session ended meanwhile.
        case abandoned
    }

    /// `nil` hides everything about buying.
    private(set) var offer: PlusProduct?
    private(set) var phase: Phase = .idle
    private var check: OfferCheck = .notAsked
    /// Not yet confirmed by the server, and whether each is current. StoreKit
    /// also reports old transactions, which must be handed over but aren't a
    /// payment that somebody is waiting for.
    private var unconfirmed: [UInt64: Bool] = [:]
    /// Current ones accepted since the user was loaded. If the server refuses
    /// one when it is sent again, it has still been accepted.
    private var accepted: Set<UInt64> = []
    /// Refused by the server. Not sent again by themselves in this session.
    private var refused: Set<UInt64> = []
    /// Current ones bought for this account that the server refused and never
    /// accepted. Apple bills for them all the same.
    @ObservationIgnored private var refusedPayments: Set<UInt64> = []
    /// Every one accepted in this session.
    @ObservationIgnored private var everAccepted: Set<UInt64> = []
    /// Ask to Buy, on the open paywall. Said there once: StoreKit never reports
    /// that a request was declined, so it must not look like a lasting state.
    /// Meanwhile nothing can be bought, since each tap would send another
    /// request, and two that are approved can become two subscriptions.
    private(set) var isRequestSent = false
    /// A request to buy was sent in this session, and no purchase has been
    /// accepted since. Kept when the paywall closes: if it is approved and then
    /// refused by the server, the account must hear about it, and Apple bills
    /// for it even if the account has been deleted meanwhile.
    @ObservationIgnored private var mayBeApproved = false
    /// Accepted, but the user hasn't been loaded since.
    private var needsRefresh = false
    /// How many transactions were accepted. A refresh that began before the
    /// last of them may not show it.
    @ObservationIgnored private var acceptedCount = 0
    /// An accepted transaction was sent while the account had no Plus. The
    /// refresh on return to the app may show Plus before the answer is here.
    @ObservationIgnored private var announcesPlus = false
    /// How often that was said.
    @ObservationIgnored private var announcements = 0

    @ObservationIgnored private var deliveries: [UInt64: (signed: String, task: Task<Delivery, Never>)] = [:]
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var planReload: Task<Void, Never>?
    @ObservationIgnored private var listener: Task<Void, Never>?
    /// Goes up whenever somebody signs in or out.
    @ObservationIgnored private var session = 0
    /// Waits before each new attempt to confirm a payment; the last repeats.
    @ObservationIgnored var retryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(60), .seconds(300)]

    /// Waits before each time the user is loaded after Apple's subscription
    /// sheet closes.
    @ObservationIgnored var planReloadDelays: [Duration] = [.zero, .seconds(2), .seconds(5), .seconds(15)]

    private let api: APIClient
    private let appStore: AppStoreClient
    private let store: Store
    private let toasts: ToastCenter
    private let accountTokens: AppAccountTokens

    init(api: APIClient, appStore: AppStoreClient, store: Store, toasts: ToastCenter, accountTokens: AppAccountTokens) {
        self.api = api
        self.appStore = appStore
        self.store = store
        self.toasts = toasts
        self.accountTokens = accountTokens
    }

    /// Otherwise it would read StoreKit's updates forever, for nobody.
    deinit { listener?.cancel() }

    var isBusy: Bool { phase == .buying || phase == .restoring || phase == .confirming }
    /// Paid for, and the account doesn't show it yet.
    var isUnconfirmed: Bool { !accepted.isEmpty || unconfirmed.values.contains(true) }
    private var needsRetry: Bool { !unconfirmed.isEmpty || needsRefresh }
    /// The server hasn't said yet whether this account has a plan by now.
    var isCheckingPlan: Bool { check == .notAsked || check == .asking }
    var isPlanUnknown: Bool { check == .hasUnknownPlan }

    enum DeletionWarning: Equatable { case billing, openRequest }

    /// What Apple may bill for after the account is gone. A payment the server
    /// doesn't know about yet, or has refused, counts too. A request from an
    /// earlier launch isn't known here.
    var deletionWarning: DeletionWarning? {
        if isUnconfirmed || !refusedPayments.isEmpty || store.user?.billing?.appStore?.willBeBilledAgain == true { return .billing }
        return mayBeApproved ? .openRequest : nil
    }

    private var ownsPlus: Bool { store.user?.ownsPlus == true }
    private var canBuy: Bool { store.user.flatMap(PlanSummary.init)?.canBuy == true }
    private var ownToken: UUID? { store.user.flatMap { accountTokens.token(for: $0.id) } }

    // MARK: - Session

    /// Renewals, approvals and purchases left unfinished arrive here. Call at
    /// launch, once.
    func startListening() {
        guard listener == nil else { return }
        let updates = appStore.updates
        listener = Task { [weak self] in
            for await transaction in updates { await self?.received(transaction) }
        }
    }

    /// At sign-in and on every return to the app.
    func resume() async {
        switch check {
        case .failed, .hasPlan, .hasUnknownPlan: await askForOffer()
        case .notAsked, .asking, .answered, .off: break
        }
        await deliverUnfinished()
    }

    /// Nothing of one account may carry over to the next. Its unfinished
    /// transactions stay with StoreKit.
    func reset() {
        session += 1
        retry?.cancel()
        retry = nil
        planReload?.cancel()
        planReload = nil
        deliveries = [:]
        offer = nil
        phase = .idle
        check = .notAsked
        unconfirmed = [:]
        accepted = []
        refused = []
        refusedPayments = []
        everAccepted = []
        isRequestSent = false
        mayBeApproved = false
        needsRefresh = false
        announcesPlus = false
    }

    /// The account is gone, and so is its claim to later transactions.
    func forgetAccount() {
        if let id = store.user?.id { accountTokens.remove(for: id) }
    }

    /// Apple's subscription sheet closed. Apple tells the server what changed,
    /// not the app, and that can take longer than closing the sheet. The user
    /// is loaded every time, not until something changes: somebody who cancels
    /// and changes their mind makes two changes, and the first isn't the last.
    func subscriptionManaged() {
        planReload?.cancel()
        planReload = Task { [store, planReloadDelays] in
            for delay in planReloadDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                _ = try? await store.refreshUser()
            }
        }
    }

    // MARK: - Offer

    /// Called by the places that offer Plus. Only the first call asks.
    func loadOffer() {
        guard check == .notAsked, canBuy else { return }
        // Not tied to the view: it may go away before the answer.
        Task { await askForOffer() }
    }

    /// From "Try again" when the plan couldn't be loaded.
    func reloadPlan() async { await askForOffer() }

    private func askForOffer() async {
        guard check != .asking, canBuy else { return }
        let session = self.session
        check = .asking
        let answer = await start()
        guard session == self.session else { return }
        if case let .ready(product, _) = answer { offer = product }
        // The payment of an earlier installation may be waiting for the token.
        await deliverUnfinished()
    }

    /// Asks the server what to buy and the App Store for its price.
    private func start() async -> Start {
        guard let id = store.user?.id else { return .failed }
        let session = self.session
        do {
            let answer = try await api.startAppStorePurchase()
            guard session == self.session else { return .failed }
            accountTokens.save(answer.appAccountToken, for: id)
            let product = try await appStore.product(id: answer.productId)
            guard session == self.session else { return .failed }
            guard let product else {
                check = .failed
                return .failed
            }
            check = .answered
            return .ready(product, accountToken: answer.appAccountToken)
        } catch {
            guard session == self.session else { return .failed }
            switch (error as? APIError)?.status {
            case 404:
                check = .off
                offer = nil
                return .off
            case 409:
                offer = nil
                check = .asking
                let user = try? await store.refreshUser()
                guard session == self.session else { return .failed }
                check = user == nil ? .hasUnknownPlan : .hasPlan
                return .hasPlan
            default:
                check = .failed
                return .failed
            }
        }
    }

    // MARK: - Buying

    func buy() async {
        guard let offer, !isBusy, !isUnconfirmed, !isRequestSent else { return }
        let session = self.session
        phase = .buying
        let result = await purchase(offer)
        guard session == self.session else { return }
        phase = result
        if needsRetry { scheduleRetry() }
    }

    /// The paywall opens or closes. A restore that came to nothing is over
    /// then, too. Other errors may be about a payment, so they stay.
    func clearRequest() {
        isRequestSent = false
        if phase == .failed(Self.nothingFoundMessage) || phase == .failed(Self.appStoreUnreachableMessage) { phase = .idle }
    }

    private func purchase(_ shown: PlusProduct) async -> Phase {
        let session = self.session
        let product: PlusProduct
        let accountToken: UUID
        switch await start() {
        case .off: return .failed("Linksort Plus isn't available right now.")
        case .hasPlan: return ownsPlus ? .idle : .failed("This account already has a subscription. See Plan in Account.")
        case .failed: return .failed("We couldn't start the purchase. You haven't been charged. Please try again.")
        case let .ready(current, token):
            product = current
            accountToken = token
        }
        guard session == self.session else { return .idle }
        guard product == shown else {
            offer = product
            return .failed("The price has changed. Please check it and try again.")
        }

        let outcome: PurchaseOutcome
        do {
            outcome = try await appStore.purchase(productID: product.id, accountToken: accountToken)
        } catch {
            return .failed("The App Store couldn't complete the purchase. Please try again.")
        }
        // Signed out meanwhile: the transaction waits for this account.
        guard session == self.session else { return .idle }
        switch outcome {
        case .cancelled: return .idle
        case .pending:
            isRequestSent = true
            mayBeApproved = true
            return .idle
        case .unverified: return .failed(Self.unverifiedMessage)
        case let .purchased(transaction):
            let result = await deliver(transaction)
            return await finishing([result])
        }
    }

    /// "Restore purchases". The only way a subscription moves to this account
    /// from another one, which the server allows when nobody owns it anymore.
    func restore() async {
        guard !isBusy else { return }
        let session = self.session
        phase = .restoring
        let result = await restored()
        guard session == self.session else { return }
        phase = result
        if needsRetry { scheduleRetry() }
    }

    private func restored() async -> Phase {
        let session = self.session
        var found = await appStore.currentEntitlements()
        if found.isEmpty {
            do {
                guard try await appStore.sync() else { return .idle }
            } catch {
                return .failed(Self.appStoreUnreachableMessage)
            }
            found = await appStore.currentEntitlements()
        }
        guard !found.isEmpty else { return .failed(Self.nothingFoundMessage) }
        var results: [Delivery] = []
        for transaction in found {
            guard session == self.session else { return .idle }
            results.append(await deliver(transaction))
        }
        let phase = await finishing(results)
        guard phase == .idle, !ownsPlus, session == self.session else { return phase }
        if !needsRefresh {
            // Only a transaction that StoreKit still holds for this account is
            // tried again by itself.
            for transaction in found { unconfirmed[transaction.id] = nil }
            await deliverUnfinished()
        }
        guard session == self.session, !isUnconfirmed, !ownsPlus else { return .idle }
        return .failed("We couldn't reach Linksort. Please try again.")
    }

    /// What to show once the server has answered.
    private func finishing(_ results: [Delivery]) async -> Phase {
        let session = self.session
        if needsRefresh { await refreshUser() }
        guard session == self.session, !ownsPlus else { return .idle }
        for case let .refused(message) in results { return .failed(message) }
        for case .accepted in results where !needsRefresh {
            return .failed("We have your purchase, but Linksort Plus isn't on yet. Please contact us.")
        }
        return .idle
    }

    // MARK: - Handing transactions to the server

    /// From "Try again" on an unconfirmed payment.
    func confirm() async {
        guard !isBusy else { return }
        let session = self.session
        phase = .confirming
        await deliverUnfinished()
        guard session == self.session else { return }
        if phase == .confirming { phase = .idle }
    }

    private func received(_ transaction: StoreTransaction) async {
        guard let ownToken, transaction.accountToken == ownToken else { return }
        // StoreKit reports a transaction again when it has changed, so the
        // answer may be another one now.
        refused.remove(transaction.id)
        await handle([transaction])
    }

    private func deliverUnfinished() async {
        guard let ownToken else { return }
        let session = self.session
        let known = Set(unconfirmed.keys)
        let own = await appStore.unfinishedTransactions().filter { $0.accountToken == ownToken }
        guard session == self.session else { return }
        for id in known.subtracting(own.map(\.id)) { unconfirmed[id] = nil }
        await handle(own)
    }

    private func handle(_ transactions: [StoreTransaction]) async {
        let session = self.session
        let wasUnconfirmed = isUnconfirmed
        // Only a current one can be the approved request.
        let mayBeApproved = self.mayBeApproved
        var refusal: String?
        for transaction in transactions where !refused.contains(transaction.id) {
            let result = await deliver(transaction)
            guard session == self.session else { return }
            if case let .refused(message) = result, wasUnconfirmed || (mayBeApproved && transaction.isCurrent) { refusal = message }
        }
        if needsRefresh {
            await refreshUser()
            guard session == self.session else { return }
        }
        if needsRetry { scheduleRetry() }
        guard phase != .buying, phase != .restoring else { return }
        if ownsPlus {
            phase = .idle
            isRequestSent = false
        } else if let refusal {
            isRequestSent = false
            phase = .failed(refusal)
        }
    }

    /// StoreKit can report one transaction in several ways at once. The same
    /// signed transaction is then sent once. A different one may say that it has
    /// expired or was refunded, so it is sent after the one on its way.
    private func deliver(_ transaction: StoreTransaction) async -> Delivery {
        let session = self.session
        while let running = deliveries[transaction.id] {
            let result = await running.task.value
            guard session == self.session else { return .abandoned }
            if running.signed == transaction.signed { return result }
        }
        let task = Task { () -> Delivery in
            let result = await self.send(transaction, in: session)
            // Before anyone who waits goes on.
            if session == self.session { self.deliveries[transaction.id] = nil }
            return result
        }
        deliveries[transaction.id] = (transaction.signed, task)
        return await task.value
    }

    private func send(_ transaction: StoreTransaction, in session: Int) async -> Delivery {
        guard session == self.session else { return .abandoned }
        let ownedPlus = ownsPlus
        let announcements = self.announcements
        do {
            try await api.sendAppStoreTransaction(transaction.signed)
            await transaction.finish()
            guard session == self.session else { return .abandoned }
            unconfirmed[transaction.id] = nil
            refused.remove(transaction.id)
            refusedPayments.remove(transaction.id)
            everAccepted.insert(transaction.id)
            if transaction.isCurrent {
                accepted.insert(transaction.id)
                mayBeApproved = false
            } else {
                accepted.remove(transaction.id)
            }
            needsRefresh = true
            acceptedCount += 1
            // Unless it was said while this one was on its way.
            if !ownedPlus, announcements == self.announcements { announcesPlus = true }
            return .accepted
        } catch {
            guard session == self.session else { return .abandoned }
            let error = error as? APIError
            switch error?.status {
            case 400, 409:
                unconfirmed[transaction.id] = nil
                refused.insert(transaction.id)
                if transaction.isCurrent, let ownToken, transaction.accountToken == ownToken, !everAccepted.contains(transaction.id) {
                    refusedPayments.insert(transaction.id)
                } else {
                    refusedPayments.remove(transaction.id)
                }
                return .refused(error?.status == 409 ? error?.message ?? Self.unverifiedMessage : Self.unverifiedMessage)
            case 401:
                return .abandoned
            default:
                unconfirmed[transaction.id] = transaction.isCurrent
                return .unconfirmed
            }
        }
    }

    private func refreshUser() async {
        let session = self.session
        let count = acceptedCount
        guard (try? await store.refreshUser()) != nil, session == self.session, needsRefresh, count == acceptedCount else { return }
        needsRefresh = false
        accepted = []
        if announcesPlus, ownsPlus {
            announcements += 1
            toasts.success("You have Linksort Plus")
        }
        announcesPlus = false
    }

    private func scheduleRetry() {
        guard retry == nil, !retryDelays.isEmpty else { return }
        retry = Task { [weak self, retryDelays] in
            var attempt = 0
            while true {
                try? await Task.sleep(for: retryDelays[min(attempt, retryDelays.count - 1)])
                guard !Task.isCancelled, let self else { return }
                await self.deliverUnfinished()
                guard !Task.isCancelled else { return }
                if !self.needsRetry {
                    self.retry = nil
                    return
                }
                attempt += 1
            }
        }
    }

    private static let nothingFoundMessage = "We didn't find a Linksort Plus subscription on this Apple Account."
    private static let appStoreUnreachableMessage = "We couldn't reach the App Store. Please try again."
    private static let unverifiedMessage = "We couldn't verify this purchase. Please contact us and we'll sort it out."
}

/// The token each Linksort account buys with, by user ID. The server only
/// gives it out while the account can buy, and it is needed later to tell
/// which transactions belong to the account.
struct AppAccountTokens {
    var defaults: UserDefaults = .standard
    private static let key = "appStoreAccountTokens"

    private var tokens: [String: String] {
        defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func token(for userID: String) -> UUID? {
        tokens[userID].flatMap(UUID.init(uuidString:))
    }

    func save(_ token: UUID, for userID: String) {
        defaults.set(tokens.merging([userID: token.uuidString]) { $1 }, forKey: Self.key)
    }

    func remove(for userID: String) {
        defaults.set(tokens.filter { $0.key != userID }, forKey: Self.key)
    }
}
