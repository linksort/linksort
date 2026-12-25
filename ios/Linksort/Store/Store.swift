import Foundation
import Observation
import LinksortKit

enum LoadStatus: Equatable {
    case idle
    case loading
    case loaded
    case failed(APIError)

    var isLoading: Bool { self == .loading }
    var error: APIError? { if case let .failed(e) = self { return e } else { return nil } }
}

/// In-memory cache mirroring the web app's react-query keys:
/// `user`, `links.list[filters]`, `links.detail[id]`, `conversations`.
/// All mutations update the cache the same way `hooks/links.js` etc. do.
@MainActor
@Observable
final class Store {
    let api: APIClient
    let toasts: ToastCenter

    // MARK: Cached data

    /// Every user the server sends ends up here: the refreshes, and each
    /// mutation that returns the user.
    var user: User? {
        get { storedUser }
        set {
            storedUser = newValue?.keepingNewestAIConsent(from: storedUser)
            consentRecord.update(for: storedUser)
            api.setKnownAIConsent(storedUser?.aiConsent)
        }
    }
    private var storedUser: User?
    private let consentRecord: AIConsentRecord
    private(set) var linkLists: [LinkQuery: [Link]] = [:]
    private(set) var listStatus: [LinkQuery: LoadStatus] = [:]
    /// Lists invalidated by a mutation; they refetch next time they're shown.
    private(set) var staleLists: Set<LinkQuery> = []
    private(set) var linkDetails: [String: Link] = [:]
    private(set) var detailStatus: [String: LoadStatus] = [:]
    private(set) var staleDetails: Set<String> = []
    /// Links whose summary the server refused with `402 upgrade_required`.
    private(set) var refusedSummaries: Set<String> = []
    /// The query currently shown by the Home screen (used for optimistic list updates).
    var activeQuery: LinkQuery = LinkQuery()
    /// The link currently shown by the detail screen (refetched on invalidation).
    var activeDetailId: String?

    private var inflightLists: [LinkQuery: Task<Void, Never>] = [:]
    private var inflightDetails: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var userRefreshes = 0
    /// The newest refresh whose answer has been used.
    @ObservationIgnored private var lastUserRefresh = 0

    init(api: APIClient, toasts: ToastCenter, consentRecord: AIConsentRecord = AIConsentRecord()) {
        self.consentRecord = consentRecord
        self.api = api
        self.toasts = toasts
    }

    // MARK: - Helpers

    /// `User.has` for the signed-in user.
    func has(_ feature: UserFeature) -> Bool { user?.has(feature) ?? true }

    /// `User.access(to:)`. With nobody signed in nothing may be asked for.
    func access(to feature: UserFeature) -> AIAccess { user?.access(to: feature) ?? .unanswered }

    var folderTree: Folder { user?.folderTree ?? .root }
    var tagTree: TagNode { user?.tagTree ?? .root }

    func folderName(_ id: String, fallback: String = "All") -> String {
        folderTree.resolveName(for: id, fallback: fallback)
    }

    func links(for query: LinkQuery) -> [Link]? { linkLists[query] }
    func status(for query: LinkQuery) -> LoadStatus { listStatus[query] ?? .idle }
    func link(id: String) -> Link? { linkDetails[id] }
    func status(forLink id: String) -> LoadStatus { detailStatus[id] ?? .idle }

    /// Replaces the cached user (every mutation that returns `user`).
    func setUser(_ newUser: User?) {
        if let newUser { user = newUser }
    }

    // MARK: - User

    /// Several refreshes can be on their way at once. One that is answered
    /// after a newer one, or after the account was cleared, changes nothing.
    @discardableResult
    func refreshUser() async throws -> User {
        userRefreshes += 1
        let refresh = userRefreshes
        let u = try await api.getUser()
        guard refresh > lastUserRefresh else { return u }
        lastUserRefresh = refresh
        user = u
        return u
    }

    func updateUser(_ req: UpdateUserRequest, toast: String? = "Profile updated") async throws {
        let u = try await api.updateUser(req)
        user = u
        if let toast { toasts.success(toast) }
    }

    /// The answer to `AIConsentView`.
    func setAIConsent(allowed: Bool) async throws {
        user = try await api.setAIConsent(allowed: allowed)
    }

    /// The server refused an AI request with `403 ai_consent_declined`: AI was
    /// turned off on another client. The refusal doesn't say when, so this
    /// counts as just after the answer that was `known` when the request was
    /// made: a late response can't undo it, and any real answer since then,
    /// here or elsewhere, stands.
    func noteAIDeclined(after known: AIConsent?) {
        user?.aiConsent = AIConsent(allowed: false, answeredAt: known?.answeredAt?.addingTimeInterval(0.001))
    }

    /// Link reads need the stored token. Signing out removes it while the old
    /// screens are still fading out, and their `.task`/`onChange` can still ask
    /// for links. Sending those requests would only earn a 401 and flash its
    /// error. Sign-in and launch have the token stored before any list appears.
    private var canFetch: Bool { api.hasToken }

    // MARK: - Link lists

    /// Fetches a list if it isn't cached (or is stale). `force` always refetches.
    func fetchLinks(_ query: LinkQuery, force: Bool = false) async {
        if !force, let _ = linkLists[query], !staleLists.contains(query), status(for: query) == .loaded { return }
        guard canFetch else { return }
        if let inflight = inflightLists[query] {
            await inflight.value
            return
        }
        let task = Task { @MainActor in
            if linkLists[query] == nil { listStatus[query] = .loading }
            do {
                let links = try await api.getLinks(query)
                linkLists[query] = links
                listStatus[query] = .loaded
                staleLists.remove(query)
            } catch let e as APIError {
                if e != .cancelled { listStatus[query] = .failed(e) }
            } catch {
                listStatus[query] = .failed(.unknown(error.localizedDescription))
            }
            inflightLists[query] = nil
        }
        inflightLists[query] = task
        await task.value
    }

    /// react-query `invalidateQueries(["links","list"], {refetchActive:false})`.
    func invalidateLists(except keep: LinkQuery? = nil) {
        for key in linkLists.keys where key != keep { staleLists.insert(key) }
    }

    /// Refetches the list on screen, and the others when they are next shown.
    /// The list stays up meanwhile, so nothing moves unless it changed.
    func refreshLists() async {
        invalidateLists()
        if linkLists[activeQuery] != nil { await fetchLinks(activeQuery, force: true) }
    }

    /// react-query `invalidateQueries(["links"])`: marks every cached list/detail
    /// stale and immediately refetches the ones on screen.
    func invalidateAllLinks() {
        for key in linkLists.keys { staleLists.insert(key) }
        for key in linkDetails.keys { staleDetails.insert(key) }
        let query = activeQuery
        let detail = activeDetailId
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.linkLists[query] != nil { await self.fetchLinks(query, force: true) }
            if let detail { await self.fetchLink(id: detail, force: true) }
        }
    }

    func isStale(_ query: LinkQuery) -> Bool { staleLists.contains(query) }

    private func replaceInLists(_ link: Link) {
        for (key, list) in linkLists where list.contains(where: { $0.id == link.id }) {
            linkLists[key] = list.map { $0.id == link.id ? link : $0 }
        }
    }

    private func removeFromLists(_ id: String) {
        for (key, list) in linkLists where list.contains(where: { $0.id == id }) {
            linkLists[key] = list.filter { $0.id != id }
        }
    }

    // MARK: - Link detail

    func fetchLink(id: String, force: Bool = false) async {
        if !force, linkDetails[id] != nil, !staleDetails.contains(id) { return }
        guard canFetch else { return }
        if let inflight = inflightDetails[id] {
            await inflight.value
            return
        }
        let task = Task { @MainActor in
            if linkDetails[id] == nil { detailStatus[id] = .loading }
            do {
                let link = try await api.getLink(id: id)
                linkDetails[id] = link
                detailStatus[id] = .loaded
                staleDetails.remove(id)
            } catch let e as APIError {
                if e != .cancelled { detailStatus[id] = .failed(e) }
            } catch {
                detailStatus[id] = .failed(.unknown(error.localizedDescription))
            }
            inflightDetails[id] = nil
        }
        inflightDetails[id] = task
        await task.value
    }

    // MARK: - Link mutations

    /// `useCreateLink`: prepend to the active list, replace user, invalidate others.
    @discardableResult
    func createLink(_ req: CreateLinkRequest) async throws -> Link {
        var req = req
        req.allowsAI = user?.allowsAI == true
        let env = try await api.createLink(req)
        linkLists[activeQuery, default: []].insert(env.link, at: 0)
        listStatus[activeQuery] = .loaded
        linkDetails[env.link.id] = env.link
        setUser(env.user)
        invalidateLists(except: activeQuery)
        return env.link
    }

    /// `useUpdateLink`: replace in detail + lists, replace user, toast.
    @discardableResult
    func updateLink(id: String, _ req: UpdateLinkRequest, toast: String? = "Link updated") async throws -> Link {
        do {
            let env = try await api.updateLink(id: id, req)
            setUser(env.user)
            linkDetails[id] = env.link
            detailStatus[id] = .loaded
            replaceInLists(env.link)
            if let toast { toasts.success(toast) }
            return env.link
        } catch {
            if toast != nil { toasts.error(error) }
            throw error
        }
    }

    func toggleFavorite(_ link: Link) async {
        let message = link.isFavorite ? "Link removed from favorites" : "Link added to favorites"
        _ = try? await updateLink(id: link.id, UpdateLinkRequest(isFavorite: !link.isFavorite), toast: message)
    }

    func moveToFolder(_ link: Link, folderId: String) async {
        let message = folderId == Folder.rootID ? "Link removed from folder" : "Link added to folder"
        _ = try? await updateLink(id: link.id, UpdateLinkRequest(folderId: folderId), toast: message)
    }

    func saveAnnotation(linkId: String, _ annotation: String) async throws {
        _ = try await updateLink(id: linkId, UpdateLinkRequest(annotation: annotation), toast: nil)
    }

    func saveUserTags(linkId: String, _ tags: [String]) async throws {
        _ = try await updateLink(id: linkId, UpdateLinkRequest(userTags: tags), toast: nil)
    }

    /// `useDeleteLink`.
    func deleteLink(id: String) async throws {
        do {
            let u = try await api.deleteLink(id: id)
            removeFromLists(id)
            linkDetails[id] = nil
            detailStatus[id] = nil
            setUser(u)
            invalidateLists(except: activeQuery)
            toasts.success("Link deleted")
        } catch {
            toasts.error(error)
            throw error
        }
    }

    // MARK: - Highlights (`hooks/highlights.js`)

    /// Every highlight endpoint returns the whole updated link: it replaces the
    /// detail cache, is merged into any cached list containing it, and the
    /// other lists are invalidated lazily. Errors are toasted and rethrown.
    private func applyHighlightResult(_ link: Link) {
        linkDetails[link.id] = link
        detailStatus[link.id] = .loaded
        for (key, list) in linkLists {
            if list.contains(where: { $0.id == link.id }) {
                linkLists[key] = list.map { $0.id == link.id ? link : $0 }
            } else if key.annotated {
                // The link may have just become (or stopped being) annotated.
                staleLists.insert(key)
            }
        }
    }

    /// `createHighlight`: returns the newly created highlight (the last one in
    /// the server's list).
    @discardableResult
    func createHighlight(linkId: String, quote: HighlightQuote, note: String = "") async throws -> Highlight? {
        do {
            let link = try await api.createHighlight(linkId: linkId, CreateHighlightRequest(quote: quote, note: note))
            applyHighlightResult(link)
            return link.highlights.last
        } catch {
            toasts.error(error)
            throw error
        }
    }

    /// `updateHighlightNote`.
    func updateHighlightNote(linkId: String, highlightId: String, note: String) async throws {
        do {
            let link = try await api.updateHighlight(linkId: linkId, highlightId: highlightId, UpdateHighlightRequest(note: note))
            applyHighlightResult(link)
        } catch {
            toasts.error(error)
            throw error
        }
    }

    /// `removeHighlight`.
    func removeHighlight(linkId: String, highlightId: String) async throws {
        do {
            let link = try await api.deleteHighlight(linkId: linkId, highlightId: highlightId)
            applyHighlightResult(link)
        } catch {
            toasts.error(error)
            throw error
        }
    }

    /// `useGenerateSummary`. Does nothing for an account without summaries, or
    /// one that hasn't allowed AI.
    func summarize(linkId: String) async {
        guard access(to: .summaries) == .allowed else { return }
        refusedSummaries.remove(linkId)
        let asker = user
        do {
            let link = try await api.summarizeLink(id: linkId)
            linkDetails[linkId] = link
            replaceInLists(link)
            if !link.summary.isEmpty { toasts.success("Summary generated") }
        } catch let e as APIError where e.isUpgradeRequired {
            // Still without a summary: the link page shows the Plus prompt.
            refusedSummaries.insert(linkId)
        } catch APIError.aiConsentDeclined {
            // The link page shows the AI prompt.
            if user?.id == asker?.id { noteAIDeclined(after: asker?.aiConsent) }
        } catch {
            // Marked as summarized either way, so the page doesn't ask again.
            if var l = linkDetails[linkId] {
                l.isSummarized = true
                linkDetails[linkId] = l
            }
            toasts.error(error)
        }
    }

    // MARK: - Folders

    func createFolder(name: String, parentId: String? = nil) async throws {
        let u = try await api.createFolder(CreateFolderRequest(name: name, parentId: parentId))
        user = u
        toasts.success("Folder \"\(name)\" created")
    }

    func renameFolder(_ folder: Folder, to name: String) async throws {
        let u = try await api.updateFolder(id: folder.id, UpdateFolderRequest(name: name))
        user = u
        toasts.success("Folder \"\(name)\" renamed")
    }

    func moveFolder(_ folder: Folder, toParent parentId: String) async throws {
        let u = try await api.updateFolder(id: folder.id, UpdateFolderRequest(name: folder.name, parentId: parentId))
        user = u
        toasts.success("Moved folder")
    }

    func deleteFolder(_ folder: Folder) async throws {
        let u = try await api.deleteFolder(id: folder.id)
        user = u
        // Links in the folder fall back to root.
        invalidateAllLinks()
        toasts.success("Folder \"\(folder.name)\" deleted")
    }

    // MARK: - Reset

    func clear() {
        lastUserRefresh = userRefreshes
        user = nil
        linkLists = [:]
        listStatus = [:]
        staleLists = []
        linkDetails = [:]
        detailStatus = [:]
        staleDetails = []
        refusedSummaries = []
        inflightLists.values.forEach { $0.cancel() }
        inflightDetails.values.forEach { $0.cancel() }
        inflightLists = [:]
        inflightDetails = [:]
    }
}
