import SwiftUI
import LinksortKit

/// Routes pushed onto the main `NavigationStack`. Mirrors the web app's paths.
enum Route: Hashable {
    case linkDetail(String)
    case linkEdit(String)
    case graph
    case account
    case extensions

    /// Web path used for `pageContext.route`.
    var path: String {
        switch self {
        case let .linkDetail(id): return "/links/\(id)"
        case let .linkEdit(id): return "/links/\(id)/update"
        case .graph: return "/graph"
        case .account: return "/account"
        case .extensions: return "/extensions"
        }
    }
}

@MainActor
@Observable
final class Router {
    var path: [Route] = []

    /// Compact-width drawer (hamburger) state.
    var isSidebarDrawerOpen = false
    /// Compact-width chat sheet state.
    var isChatSheetOpen = false
    /// Wide-layout chat column visibility (persisted like `isChatVisible`).
    var isChatColumnVisible: Bool {
        didSet { FilterPersistence().setChatVisible(isChatColumnVisible) }
    }
    /// "New Link" popover/sheet.
    var isNewLinkOpen = false
    /// Welcome tour sheet.
    var isTourOpen = false
    /// `AIConsentView`, when it opens by itself.
    var isAIConsentOpen = false
    /// Nothing of `AppShell` covers the page, so a sheet can open.
    var hasNoSheet: Bool { !isChatSheetOpen && !isNewLinkOpen && !isTourOpen && !isAIConsentOpen && !isSidebarDrawerOpen }
    /// Vertical scroll offset of the link detail page (drives the header title).
    var detailScrollOffset: CGFloat = 0
    /// `/links/{id}#h={highlightId}`: the highlight the detail page should scroll
    /// to once it has rendered the article. Consumed by `LinkDetailView`.
    var pendingHighlightId: String?

    init() {
        isChatColumnVisible = FilterPersistence().isChatVisible
    }

    var current: Route? { path.last }

    func push(_ route: Route) {
        path.append(route)
    }

    func pop() {
        if !path.isEmpty { path.removeLast() }
    }

    func popToRoot() {
        path.removeAll()
    }

    /// `history.replace(...)`
    func replace(with route: Route) {
        if path.isEmpty { path = [route] } else { path[path.count - 1] = route }
    }

    func showLink(_ id: String) { push(.linkDetail(id)) }
    func editLink(_ id: String) { push(.linkEdit(id)) }

    /// `/links/{id}#h={highlightId}`: opens the link page scrolled to a highlight.
    func showLink(_ id: String, highlightId: String) {
        pendingHighlightId = highlightId
        push(.linkDetail(id))
    }

    /// Navigates home (`/`) and closes drawers.
    func goHome() {
        popToRoot()
        isSidebarDrawerOpen = false
    }

    /// Following any in-app link from the sidebar (folder, tag, Favorites, …)
    /// returns to the list and, in the mobile drawer, closes it so the results
    /// are visible (`onNavigate` in `Sidebar.jsx`).
    func navigateFromSidebar() {
        popToRoot()
        isSidebarDrawerOpen = false
    }

    /// Current web route path for chat page context.
    var routePath: String { current?.path ?? "/" }
}
