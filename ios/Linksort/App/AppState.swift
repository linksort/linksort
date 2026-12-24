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

    private(set) var session: SessionState = .loading
    /// Why the sign-in screen is showing: the session ended (a 401), or the
    /// account is on the free plan and so cannot use the app. Cleared by the
    /// next sign-in attempt.
    private(set) var signedOutReason: String?
    /// One user refresh at a time in answer to `402 upgrade_required`.
    private var isCheckingPlan = false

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

    init(keychain: KeychainManaging? = nil, session urlSession: URLSession? = nil) {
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
        self.store = Store(api: api, toasts: toasts)
        if AppState.isUITestMock || AppState.isScreenshotMode {
            // Isolated, reset-on-launch settings so scripted runs never inherit
            // a persisted view/sort/group from an earlier session.
            let suite = "com.linksort.Linksort.scripted"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            defaults.removePersistentDomain(forName: suite)
            self.filters = FilterState(persistence: FilterPersistence(defaults: defaults))
        } else {
            self.filters = FilterState()
        }
        self.router = Router()
        self.chat = ChatModel(api: api, toasts: toasts)
        api.setUnauthorizedHandler { [weak self] in
            Task { @MainActor in self?.handleUnauthorized() }
        }
        api.setUpgradeRequiredHandler { [weak self] in
            Task { @MainActor in await self?.handleUpgradeRequired() }
        }
        // Every user the server sends passes through `Store.user`, so this
        // covers each refresh and each mutation that returns the user. It runs
        // on the next turn so the store finishes what it was doing first.
        store.onFreePlan = { [weak self] in
            Task { @MainActor in self?.endSessionIfFreePlan() }
        }
    }

    var isSignedIn: Bool { session == .signedIn }

    // MARK: - Bootstrap

    func bootstrap() async {
        guard keychain.hasToken() else {
            session = .signedOut
            await screenshotSignInIfNeeded()
            return
        }
        do {
            try await store.refreshUser()
            // A stored token whose account is now on the free plan: straight
            // to the sign-in screen, without showing the app first.
            if endSessionIfFreePlan() { return }
            session = .signedIn
            applyMockRouteIfNeeded()
        } catch let e as APIError {
            switch e {
            case .unauthorized:
                keychain.deleteToken()
                session = .signedOut
            case .cancelled:
                break
            default:
                session = .offline(e)
            }
        } catch {
            session = .offline(.unknown(error.localizedDescription))
        }
    }

    /// Refetch the user when the app returns to the foreground. A failed
    /// refresh changes nothing: only an answer from the server can end the
    /// session (a 401, or a user on the free plan).
    func refreshOnForeground() async {
        guard session == .signedIn else {
            if case .offline = session { await bootstrap() }
            return
        }
        _ = try? await store.refreshUser()
        endSessionIfFreePlan()
    }

    // MARK: - Plan

    /// For this release only accounts with Linksort Plus can use the app
    /// (`User.canUseApp`). When the user the server last sent is on the free
    /// plan, this ends the session exactly as signing out does, so the token
    /// leaves the Keychain and the Share and Safari extensions with it, and
    /// says why on the sign-in screen. Returns whether it did.
    @discardableResult
    private func endSessionIfFreePlan() -> Bool {
        guard let user = store.user, !user.canUseApp else { return false }
        turnAwayFreeAccount()
        return true
    }

    private func turnAwayFreeAccount() {
        signOut()
        signedOutReason = User.plusRequiredMessage
    }

    /// The server refused an AI request with `402 upgrade_required`. Refresh
    /// the user once to see whether the account still has its plan. If it is
    /// now free, `endSessionIfFreePlan` signs out. Otherwise, or if the
    /// refresh fails, say only that the feature isn't available: the request
    /// is not retried, and the server's message (which says to upgrade) is
    /// never shown.
    private func handleUpgradeRequired() async {
        guard session == .signedIn, !isCheckingPlan else { return }
        isCheckingPlan = true
        defer { isCheckingPlan = false }
        _ = try? await store.refreshUser()
        if endSessionIfFreePlan() { return }
        guard session == .signedIn else { return }
        // One screen can make several AI requests; say it once.
        guard !toasts.toasts.contains(where: { $0.title == APIError.unavailableMessage }) else { return }
        toasts.error(APIError.unavailableMessage)
    }

    // MARK: - Auth

    func signIn(email: String, password: String) async throws {
        signedOutReason = nil
        let user = try await api.signIn(email: email, password: password)
        guard user.canUseApp else {
            // Nothing was stored. Signing out also ends the cookie session
            // that the server opened for this request.
            turnAwayFreeAccount()
            return
        }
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
    /// Keychain item, so the token of an account that is turned away must
    /// never get there. The sign-in screen stays up meanwhile.
    private func signIn(webToken token: String) async {
        signedOutReason = nil
        do {
            let user = try await api.getUser(token: token)
            guard user.canUseApp else {
                turnAwayFreeAccount()
                return
            }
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
        keychain.saveToken(token)
        store.user = user
        signedOutReason = nil
        filters.resetAll()
        router.popToRoot()
        session = .signedIn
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
        clearLocalSession()
    }

    private func clearLocalSession() {
        keychain.deleteToken()
        // Belt and braces for the extensions: nothing else may keep a user's
        // credentials or data around after this point.
        api.session.configuration.urlCache?.removeAllCachedResponses()
        store.clear()
        chat.reset()
        router.popToRoot()
        router.isChatSheetOpen = false
        router.isSidebarDrawerOpen = false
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
