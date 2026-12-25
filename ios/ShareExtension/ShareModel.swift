import Foundation
import UniformTypeIdentifiers
import UIKit
import LinksortKit

/// Drives the Share Extension UI. Mirrors the Safari extension's `popover.js`:
/// read the token from the shared Keychain, extract the URL, POST it, show a
/// checkmark or an error, and auto-dismiss.
@MainActor
@Observable
final class ShareModel {
    enum State: Equatable {
        case loading
        case signedOut
        case saving
        case saved(Link)
        case error(String)
    }

    struct SharedPage {
        var url: URL
        var title: String?
        var favicon: String?
        var description: String?
        var image: String?
    }

    private(set) var state: State = .loading
    private(set) var folders: Folder = .root
    private(set) var isUpdating = false
    private(set) var autoDismissCancelled = false
    private var dismissTask: Task<Void, Never>?

    let keychain: KeychainManaging
    let api: APIClient
    let complete: () -> Void

    init(keychain: KeychainManaging = KeychainManager.shared, complete: @escaping () -> Void) {
        self.keychain = keychain
        self.api = APIClient(baseURL: LinksortConfig.baseURL, tokenProvider: keychain)
        self.complete = complete
    }

    // MARK: - Flow

    func start(with items: [NSExtensionItem]) async {
        guard keychain.hasToken() else {
            state = .signedOut
            return
        }
        guard let page = await extractPage(from: items) else {
            state = .error("This cannot be saved to Linksort")
            return
        }
        await save(page)
    }

    private func save(_ page: SharedPage) async {
        state = .saving
        let req = CreateLinkRequest(
            url: page.url.absoluteString,
            title: page.title,
            favicon: URLExtraction.httpsOnly(page.favicon),
            description: page.description,
            image: page.image.flatMap { $0.lowercased().hasPrefix("http") ? $0 : nil },
            allowsAI: AIConsentRecord().allowsAI(token: keychain.getToken())
        )
        do {
            let env = try await api.createLink(req)
            if let u = env.user { folders = u.folderTree }
            state = .saved(env.link)
            scheduleDismiss()
        } catch let e as APIError {
            switch e {
            case .unauthorized:
                keychain.deleteToken()
                state = .error("It looks like you'll have to sign in again.")
            case .server(403, _):
                keychain.deleteToken()
                state = .error("It looks like you'll have to sign in again.")
            case .server(400, _) where e.isDuplicateLink:
                // Treat duplicates as success, like the browser extension.
                state = .saved(Link(id: "", url: page.url.absoluteString, title: page.title ?? page.url.absoluteString))
                scheduleDismiss()
            case .server(400, _), .server(_, _):
                state = .error(e.message)
            case .network:
                state = .error("Failure to launch. Check your connection and try again.")
            default:
                state = .error("Something went wrong.")
            }
        } catch {
            state = .error("Something went wrong.")
        }
    }

    private func scheduleDismiss(after seconds: Double = 1.4) {
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.complete()
        }
    }

    /// Called when the user starts organizing; keeps the sheet open.
    func cancelAutoDismiss() {
        autoDismissCancelled = true
        dismissTask?.cancel()
        dismissTask = nil
        if folders.children.isEmpty {
            Task { await loadFolders() }
        }
    }

    func loadFolders() async {
        if let u = try? await api.getUser() { folders = u.folderTree }
    }

    func done() {
        dismissTask?.cancel()
        complete()
    }

    // MARK: - Post-save tweaks

    func toggleFavorite() async {
        guard case let .saved(link) = state, !link.id.isEmpty else { return }
        isUpdating = true
        defer { isUpdating = false }
        if let env = try? await api.updateLink(id: link.id, UpdateLinkRequest(isFavorite: !link.isFavorite)) {
            state = .saved(env.link)
        }
    }

    func move(toFolder folderId: String) async {
        guard case let .saved(link) = state, !link.id.isEmpty else { return }
        isUpdating = true
        defer { isUpdating = false }
        if let env = try? await api.updateLink(id: link.id, UpdateLinkRequest(folderId: folderId)) {
            state = .saved(env.link)
            if let u = env.user { folders = u.folderTree }
        }
    }

    // MARK: - Extraction

    /// Prefers `public.url`, then the Safari JavaScript preprocessing results,
    /// then plain text containing a URL. Rejects non-http(s) URLs.
    func extractPage(from items: [NSExtensionItem]) async -> SharedPage? {
        let providers = items.flatMap { $0.attachments ?? [] }

        // 1. Safari web page (JavaScript preprocessing results) — richest metadata.
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
            if let dict = await loadItem(p, type: UTType.propertyList.identifier) as? [String: Any],
               let results = dict[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any],
               let raw = results["URL"] as? String, let url = URLExtraction.webURL(from: URL(string: raw)) {
                return SharedPage(
                    url: url,
                    title: nonEmpty(results["title"] as? String),
                    favicon: nonEmpty(results["favicon"] as? String),
                    description: nonEmpty(results["description"] as? String),
                    image: nonEmpty(results["image"] as? String)
                )
            }
        }

        // 2. A plain URL.
        var fallbackTitle: String?
        for item in items {
            if let t = item.attributedContentText?.string, !t.isEmpty { fallbackTitle = t }
            if let t = item.attributedTitle?.string, !t.isEmpty { fallbackTitle = t }
        }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let loaded = await loadItem(p, type: UTType.url.identifier)
            let url = (loaded as? URL) ?? (loaded as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (loaded as? String).flatMap { URL(string: $0) }
            if let url {
                if let web = URLExtraction.webURL(from: url) {
                    let title = (fallbackTitle.map { URLExtraction.firstWebURL(in: $0) == nil ? $0 : nil } ?? nil)
                    return SharedPage(url: web, title: title)
                }
                return nil
            }
        }

        // 3. Text containing a URL.
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let loaded = await loadItem(p, type: UTType.plainText.identifier)
            let text = (loaded as? String) ?? (loaded as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? (loaded as? NSAttributedString)?.string
            if let text, let url = URLExtraction.firstWebURL(in: text) {
                return SharedPage(url: url)
            }
        }
        if let t = fallbackTitle, let url = URLExtraction.firstWebURL(in: t) {
            return SharedPage(url: url)
        }
        return nil
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    private func loadItem(_ provider: NSItemProvider, type: String) async -> Any? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }
}
