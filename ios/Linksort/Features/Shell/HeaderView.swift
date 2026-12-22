import SwiftUI
import LinksortKit

/// `Header.jsx`: context title on the left; New Link, Feedback, chat toggle and
/// the settings menu on the right as `sm` controls. 4rem tall (3.5rem on
/// compact widths), white, 1pt `gray.100` bottom border.
struct HeaderView: View {
    let isWide: Bool
    let showsChatToggle: Bool

    @Environment(AppState.self) private var app
    @Environment(Router.self) private var router
    @Environment(Store.self) private var store
    @Environment(FilterState.self) private var filters
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Scroll offset of the link detail page, used to reveal its title.
    private var detailScrollOffset: CGFloat { router.detailScrollOffset }

    private var title: String {
        switch router.current {
        case .none:
            return filters.headerTitle(folderName: store.folderName(filters.folderId))
        case let .linkDetail(id):
            return detailScrollOffset > 200 ? (store.link(id: id)?.title ?? "") : ""
        case .linkEdit:
            return "Edit link"
        case .graph:
            return "Graph"
        case .account:
            return "Account"
        case .extensions:
            return ""
        }
    }

    private var titleOpacity: Double {
        if case .linkDetail = router.current { return detailScrollOffset > 400 ? 1 : 0 }
        return 1
    }

    var body: some View {
        HStack(spacing: 12) {
            if let current = router.current, !isLinkDetail(current) {
                LSIconButton(systemImage: "chevron.left", label: "Back", variant: .ghost, size: .sm) { router.pop() }
            }
            Text(title)
                .font(.lsHeaderTitle)
                .kerning(-0.18)
                .foregroundStyle(Theme.Colors.gray800)
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(titleOpacity)
                .animation(.easeInOut(duration: 0.2), value: titleOpacity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("header-title")
            Spacer(minLength: 8)
            if isWide { wideControls } else { compactControls }
        }
        .padding(.horizontal, isWide ? 24 : 16)
        .frame(height: isWide ? Theme.Layout.headerHeight : Theme.Layout.headerHeightCompact)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }
    }

    private func isLinkDetail(_ r: Route) -> Bool {
        if case .linkDetail = r { return true }
        return false
    }

    // MARK: Wide (≥1024 web)

    private var wideControls: some View {
        HStack(spacing: 8) {
            Button { router.isNewLinkOpen = true } label: {
                LSLabel(title: "New Link", systemImage: "plus", iconSize: 10)
            }
            .buttonStyle(.ls(.brand, size: .sm))
            .accessibilityIdentifier("new-link")

            SwiftUI.Link(destination: LinksortConfig.feedbackURL) {
                Text("Feedback")
            }
            .buttonStyle(.ls(.solid, size: .sm))

            if showsChatToggle {
                LSIconButton(systemImage: "bubble.left", label: router.isChatColumnVisible ? "Hide chat" : "Show chat", variant: router.isChatColumnVisible ? .solidActive : .solid, size: .sm) {
                    router.isChatColumnVisible.toggle()
                }
                .accessibilityIdentifier("chat-toggle")
            } else {
                LSIconButton(systemImage: "bubble.left", label: "Open chat", variant: .solid, size: .sm) {
                    router.isChatSheetOpen = true
                }
                .accessibilityIdentifier("chat-toggle")
            }

            UserMenu(joined: false)
        }
    }

    // MARK: Compact (mobile web header): the same `sm` buttons, joined.

    private var compactControls: some View {
        HStack(spacing: 0) {
            LSIconButton(systemImage: "plus", label: "New link", variant: .brand, size: .sm, radius: 0) {
                router.isNewLinkOpen = true
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.lg, bottomLeadingRadius: Theme.Radius.lg))
            .accessibilityIdentifier("new-link")
            LSIconButton(systemImage: "line.3.horizontal", label: "Open menu", variant: .solid, size: .sm, radius: 0) {
                router.isSidebarDrawerOpen = true
            }
            .accessibilityIdentifier("open-sidebar")
            Rectangle().fill(Theme.Colors.gray200).frame(width: 1, height: Theme.Layout.buttonHeightSm)
            LSIconButton(systemImage: "bubble.left", label: "Open chat", variant: .solid, size: .sm, radius: 0) {
                router.isChatSheetOpen = true
            }
            .accessibilityIdentifier("chat-toggle")
            Rectangle().fill(Theme.Colors.gray200).frame(width: 1, height: Theme.Layout.buttonHeightSm)
            UserMenu(joined: true)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
    }
}
