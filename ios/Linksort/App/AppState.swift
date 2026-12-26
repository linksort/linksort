import SwiftUI
import LinksortKit

enum SessionState: Equatable {
    /// Checking the Keychain / fetching the user on launch.
    case loading
    case signedOut
    case signedIn
    /// We have a token but couldn't reach the server.
    case offline(APIError)
}

/// Root object owning the API client, caches and session state.
@MainActor
@Observable
final class AppState {
    let keychain: KeychainManaging
    let api: APIClient
    let toasts: ToastCenter
    let store: Store
    let filters: FilterState
    let router: Router
    let chat: ChatModel
    let purchases: PlusPurchases

    private(set) var session: SessionState = .loading
    /// Why the sign-in screen is showing when the session ended by itself (a
    /// 401). Cleared by the next sign-in attempt.
    private(set) var signedOutReason: String?
    /// One user refresh at a time in answer to `402 upgrade_required`.
    private var isRefreshingFeatures = false
    /// `AIConsentView` opens by itself once per launch and account.
    private var hasOfferedAIConsent = false
    /// Waits before each further time the links are fetched after a return.
    @ObservationIgnored var lateSaveDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8)]
    @ObservationIgnored private var lateSaves: Task<Void, Never>?

    static let isUITestMock = ProcessInfo.processInfo.arguments.contains("-UITestMock")
    /// With `-UITestMock`, start already signed in (skips the sign-in screen).
    static let isMockSignedIn = ProcessInfo.processInfo.arguments.contains("-MockSignedIn")
    /// `-ScreenshotMode` (DEBUG builds only): talk to the real backend, sign in with
    /// `-ScreenshotEmail`/`-ScreenshotPassword`, skip the welcome tour, and honour
    /// `-MockRoute`. Used by `scripts/screenshots.sh` for App Store screenshots.
    static let isScreenshotMode: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-ScreenshotMode")
        #else
        return false
        #endif
    }()
    /// In screenshot mode the automatic link review is skipped for determinism
    /// unless `-ScreenshotLinkReview` is also passed.
    static let screenshotAllowsLinkReview = ProcessInfo.processInfo.arguments.contains("-ScreenshotLinkReview")
    /// True when launch arguments may drive navigation (`-MockRoute`).
    static var allowsScriptedNavigation: Bool { isUITestMock || isScreenshotMode }

    init(keychain: KeychainManaging? = nil, session urlSession: URLSession? = nil, appStore: AppStoreClient? = nil, accountTokens: AppAccountTokens = AppAccountTokens()) {
        #if DEBUG
        AppState.applyBaseURLOverrideArgument()
        #endif
        let kc: KeychainManaging
        let s: URLSession
        if AppState.isUITestMock {
            kc = InMemoryKeychain(token: AppState.isMockSignedIn ? "mock-token-1234" : nil)
            s = MockServer.makeSession()
        } else if AppState.isScreenshotMode {
            // Keep screenshot sessions out of the real Keychain.
            kc = InMemoryKeychain()
            s = URLSession(configuration: .ephemeral)
        } else {
            kc = keychain ?? KeychainManager.shared
            s = urlSession ?? URLSession(configuration: {
                let c = URLSessionConfiguration.default
                c.waitsForConnectivity = false
                c.timeoutIntervalForRequest = 60
                // API responses are the signed-in user's data; never let them
                // land in the on-disk URL cache where they would outlive a
                // sign-out. (Cover images load through `AsyncImage`, not here.)
                c.urlCache = nil
                c.requestCachePolicy = .reloadIgnoringLocalCacheData
                return c
            }())
        }
        self.keychain = kc
        self.api = APIClient(baseURL: LinksortConfig.baseURL, session: s, tokenProvider: kc)
        let toasts = ToastCenter()
        self.toasts = toasts
        let isScripted = AppState.isUITestMock || AppState.isScreenshotMode
        let store = Store(api: api, toasts: toasts, consentRecord: isScripted ? AIConsentRecord(defaults: UserDefaults(suiteName: "com.linksort.Linksort.scripted-consent") ?? .standard) : AIConsentRecord())
        self.store = store
        if isScripted {
            // Isolated, reset-on-launch settings so scripted runs never inherit
            // a persisted view/sort/group from an earlier session.
            let suite = "com.linksort.Linksort.scripted"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            self.filters = FilterState(persistence: FilterPersistence(defaults: defaults))
            self.purchases = PlusPurchases(api: api, appStore: appStore ?? AppState.makeAppStore(), store: store, toasts: toasts, accountTokens: AppAccountTokens(defaults: defaults))
        } else {
            self.filters = FilterState()
            self.purchases = PlusPurchases(api: api, appStore: appStore ?? AppState.makeAppStore(), store: store, toasts: toasts, accountTokens: accountTokens)
        }
        self.router = Router()
        self.chat = ChatModel(api: api, toasts: toasts, access: { store.access(to: .assistant) })
        api.setUnauthorizedHandler { [weak self] in
            Task { @MainActor in self?.handleUnauthorized() }
        }
        api.setUpgradeRequiredHandler { [weak self] in
            Task { @MainActor in await self?.handleUpgradeRequired() }
        }
        api.setAIConsentDeclinedHandler { [weak self] known in
            Task { @MainActor in
                guard let self, self.isSignedIn else { return }
                self.store.noteAIDeclined(after: known)
            }
        }
    }

    /// UI tests never reach StoreKit.
    private static func makeAppStore() -> AppStoreClient {
        if isUITestMock { return FakeAppStore.fromLaunchArguments() }
        return StoreKitClient()
    }

    var isSignedIn: Bool { session == .signedIn }

    // MARK: - Bootstrap

    func bootstrap() async {
        guard keychain.hasToken() else {
            session = .signedOut
            await screenshotSignInIfNeeded()
            return
        }
        let token = keychain.getToken()
        do {
            try await store.refreshUser()
            session = .signedIn
            applyMockRouteIfNeeded()
            Task { await purchases.resume() }
        } catch let e as APIError {
            switch e {
            case .unauthorized:
                keychain.deleteToken()
                session = .signedOut
            case .cancelled:
                // An extension can remove or replace the token meanwhile. Start
                // again with what is stored now; otherwise the app would stay
                // on its loading screen.
                if keychain.getToken() != token { await bootstrap() }
            default:
                session = .offline(e)
            }
        } catch {
            session = .offline(.unknown(error.localizedDescription))
        }
    }

    /// Refetch the user and the links when the app returns to the foreground:
    /// links may have been saved from the share sheet or Safari. A failed
    /// refresh changes nothing: only a 401 can end the session.
    func refreshOnForeground() async {
        fetchLateSaves()
        guard session == .signedIn else {
            if case .offline = session { await bootstrap() }
            return
        }
        _ = try? await store.refreshUser()
        async let resumed: Void = purchases.resume()
        await store.refreshLists()
        await resumed
    }

    /// Somebody who saves a link in Safari and comes straight here is faster
    /// than the server, which reads the page first.
    private func fetchLateSaves() {
        lateSaves?.cancel()
        lateSaves = Task { [weak self, lateSaveDelays] in
            for delay in lateSaveDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                guard session == .signedIn, store.linkLists[store.activeQuery] != nil else { continue }
                await store.fetchLinks(store.activeQuery, force: true)
            }
        }
    }

    // MARK: - Plan

    /// The server refused an AI request with `402 upgrade_required`, so what
    /// the app knows about the account is out of date. Refresh the user once;
    /// the session goes on whatever comes back. The screen that asked shows
    /// the Plus prompt (`ChatModel.isPlusPromptShown`, `Store.refusedSummaries`).
    private func handleUpgradeRequired() async {
        guard session == .signedIn, !isRefreshingFeatures else { return }
        isRefreshingFeatures = true
        defer { isRefreshingFeatures = false }
        _ = try? await store.refreshUser()
    }

    // MARK: - AI consent

    /// Whether to open `AIConsentView` without being asked to. The welcome
    /// tour goes first.
    var shouldOfferAIConsent: Bool {
        guard isSignedIn, !AppState.isScreenshotMode, !hasOfferedAIConsent, let user = store.user else { return false }
        return user.needsAIConsent && !shouldShowTour
    }

    func offerAIConsent() {
        guard shouldOfferAIConsent else { return }
        noteAIConsentShown()
        router.isAIConsentOpen = true
    }

    /// Opened from a prompt or Account counts too.
    func noteAIConsentShown() { hasOfferedAIConsent = true }

    // MARK: - Auth

    func signIn(email: String, password: String) async throws {
        signedOutReason = nil
        let user = try await api.signIn(email: email, password: password)
        complete(with: user, token: user.token)
    }

    /// The new account is signed in; `shouldShowTour` is true for it.
    func signUp(_ request: SignUpRequest) async throws {
        signedOutReason = nil
        let user = try await api.signUp(request)
        complete(with: user, token: user.token)
    }

    func forgotPassword(email: String) async throws {
        try await api.forgotPassword(email: email)
    }

    /// Handles `linksort://oauth-callback?token=…` from the web sign-in fallback.
    func handleOAuthCallback(url: URL) async -> Bool {
        guard url.scheme == LinksortConfig.urlScheme else { return false }
        if AppState.allowsScriptedNavigation, url.host == "mock" {
            handleMockNavigation(url)
            return true
        }
        guard url.host == "oauth-callback" else { return false }
        guard let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty else {
            return false
        }
        await signIn(webToken: token)
        return true
    }

    /// The web sign-in hands back a bare token. Ask the server whose it is
    /// before storing it: the Share and Safari extensions read the same
    /// Keychain item, so a bad token must never get there. The sign-in screen
    /// stays up meanwhile.
    private func signIn(webToken token: String) async {
        signedOutReason = nil
        do {
            let user = try await api.getUser(token: token)
            complete(with: user, token: token)
        } catch let e as APIError {
            switch e {
            case .cancelled: break
            case .unauthorized: toasts.error("That sign-in didn't work. Please try again.")
            default: toasts.error("We couldn't sign you in.", description: e.message)
            }
        } catch {
            toasts.error("We couldn't sign you in.", description: error.localizedDescription)
        }
    }

    private func complete(with user: User, token: String) {
        guard !token.isEmpty else {
            toasts.error("The server did not return an API token.")
            return
        }
        // Nothing of an account that was signed in before may carry over.
        store.clear()
        chat.reset()
        purchases.reset()
        hasOfferedAIConsent = false
        keychain.saveToken(token)
        store.user = user
        signedOutReason = nil
        filters.resetAll()
        router.popToRoot()
        session = .signedIn
        Task { await purchases.resume() }
    }

    /// Signs out everywhere at once: the token is removed from the shared
    /// Keychain, which is the only place the Share Extension and the Safari
    /// extension look, so they are signed out by the same call. The server-side
    /// sign-out only affects cookie sessions (the bearer token is long-lived) and
    /// is fire-and-forget.
    func signOut() {
        clearLocalSession()
        let client = api
        Task.detached { try? await client.signOut() }
    }

    func deleteAccount() async throws {
        try await api.deleteUser()
        purchases.forgetAccount()
        clearLocalSession()
    }

    private func clearLocalSession() {
        keychain.deleteToken()
        // Belt and braces for the extensions: nothing else may keep a user's
        // credentials or data around after this point.
        api.session.configuration.urlCache?.removeAllCachedResponses()
        store.clear()
        chat.reset()
        purchases.reset()
        router.popToRoot()
        router.isChatSheetOpen = false
        router.isSidebarDrawerOpen = false
        router.isAIConsentOpen = false
        filters.resetAll()
        session = .signedOut
    }

    private func handleUnauthorized() {
        guard session == .signedIn || session == .loading else { return }
        if session == .signedIn {
            signedOutReason = "Your session is no longer valid. Please sign in again."
        }
        clearLocalSession()
    }

    // MARK: - Welcome tour

    var shouldShowTour: Bool {
        guard !AppState.isScreenshotMode, let u = store.user else { return false }
        return !u.hasSeenWelcomeTour
    }

    func markTourCompleted() async {
        guard let u = store.user, !u.hasSeenWelcomeTour else { return }
        try? await store.updateUser(UpdateUserRequest(hasSeenWelcomeTour: true), toast: nil)
    }

    // MARK: - Chat page context

    func currentPageContext() -> PageContext {
        var query = filters.query.pageContextQuery
        switch router.current {
        case let .linkDetail(id), let .linkEdit(id):
            query = ["linkId": id]
        case .graph, .account, .extensions:
            break
        case .none:
            break
        }
        return PageContext(route: router.routePath, query: query)
    }
}

// MARK: - Local backend (DEBUG)

#if DEBUG
extension AppState {
    /// `-BaseURLOverride http://127.0.0.1:8080` persists the origin in the shared
    /// app-group defaults (`LinksortConfig.baseURLOverride`) so the Share
    /// Extension and the Safari extension talk to the same backend as the app.
    /// Pass an empty string to clear it. Used by the share-sheet end-to-end UI
    /// test and when running the backend from the `linksort` repo locally.
    fileprivate static func applyBaseURLOverrideArgument() {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-BaseURLOverride"), idx + 1 < args.count else { return }
        let raw = args[idx + 1]
        LinksortConfig.baseURLOverride = raw.isEmpty ? nil : URL(string: raw)
    }
}
#endif

// MARK: - Mock-mode navigation (UI tests / simulator smoke tests)

extension AppState {
    /// `linksort://mock/<route>?...` — only honoured with `-UITestMock`. Lets the
    /// UI tests and `scripts/sim-run.sh` drive the app without tapping:
    /// routes: `home`, `detail?id=`, `edit?id=`, `graph`, `account`, `extensions`,
    /// `sidebar`, `chat`, `newlink`, `tour`, `view?setting=condensed|tall|tiles`,
    /// `filters?favorite=1&search=…&tag=…&folder=…`.
    /// Screenshot mode: sign in with the credentials passed as launch arguments.
    fileprivate func screenshotSignInIfNeeded() async {
        guard AppState.isScreenshotMode else { return }
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let email = value("-ScreenshotEmail"), let password = value("-ScreenshotPassword") else { return }
        do {
            try await signIn(email: email, password: password)
            applyMockRouteIfNeeded()
        } catch {
            toasts.error(error)
        }
    }

    /// `-MockRoute "detail?id=l1"` launch argument (same routes as the URL form).
    fileprivate func applyMockRouteIfNeeded() {
        guard AppState.allowsScriptedNavigation else { return }
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-MockRoute"), idx + 1 < args.count,
              let url = URL(string: "linksort://mock/" + args[idx + 1]) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.6))
            handleMockNavigation(url)
        }
    }

    fileprivate func handleMockNavigation(_ url: URL) {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let q = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        router.isSidebarDrawerOpen = false
        router.isChatSheetOpen = false
        router.isNewLinkOpen = false
        router.isTourOpen = false
        switch url.path {
        case "/home": router.popToRoot()
        case "/detail":
            router.popToRoot()
            if let id = q["id"] {
                router.showLink(id)
            } else {
                // No id: open the n-th link of the current list (default first).
                let index = Int(q["index"] ?? "0") ?? 0
                Task { @MainActor in
                    await store.fetchLinks(filters.query)
                    if let links = store.links(for: filters.query), links.indices.contains(index) {
                        router.showLink(links[index].id)
                    }
                }
            }
        case "/edit": router.popToRoot(); if let id = q["id"] { router.editLink(id) }
        case "/graph": router.popToRoot(); router.push(.graph)
        case "/account": router.popToRoot(); router.push(.account)
        case "/extensions": router.popToRoot(); router.push(.extensions)
        case "/sidebar": router.isSidebarDrawerOpen = true
        case "/chat":
            router.isChatSheetOpen = true
            if let message = q["send"], !message.isEmpty {
                Task { @MainActor in
                    await chat.load()
                    chat.send(message, pageContext: currentPageContext())
                }
            }
        case "/newlink": router.isNewLinkOpen = true
        case "/tour": router.isTourOpen = true
        case "/view": if let v = ViewSetting(rawValue: q["setting"] ?? "") { filters.setView(v) }
        case "/filters":
            router.popToRoot()
            if let f = q["folder"] { filters.goToFolder(f) }
            if let t = q["tag"] { filters.goToTag(t) }
            if let u = q["usertag"] { filters.goToUserTag(u) }
            if q["favorite"] == "1" { filters.favorite = true }
            if q["annotated"] == "1" { filters.annotated = true }
            if let s = q["search"] { filters.setSearch(s) }
            if let p = q["page"], let n = Int(p) { filters.page = n }
            if q["group"] == "day" { if filters.group != .day { filters.toggleGroup() } }
        default: break
        }
    }
}
