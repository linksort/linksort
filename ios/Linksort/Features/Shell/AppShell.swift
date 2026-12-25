import SwiftUI
import LinksortKit

/// `AppLayout.jsx`: sidebar (fixed on wide layouts, drawer on compact), header,
/// main content and the chat panel (trailing column on wide iPad, sheet otherwise).
struct AppShell: View {
    @Environment(AppState.self) private var app
    @Environment(Router.self) private var router
    @Environment(Store.self) private var store
    @Environment(ChatModel.self) private var chat
    @Environment(\.horizontalSizeClass) private var sizeClass

    private static var isPresenting: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
    }

    var body: some View {
        @Bindable var router = router
        GeometryReader { geo in
            let wide = sizeClass == .regular && geo.size.width >= 700
            let showChatColumn = wide && router.isChatColumnVisible && geo.size.width >= 1100
            HStack(spacing: 0) {
                if wide {
                    SidebarView(isDrawer: false)
                        .frame(width: Theme.Layout.sidebarWidth)
                    Rectangle().fill(Theme.Colors.gray100).frame(width: 1)
                }
                MainColumn(isWide: wide, showsChatToggle: wide && geo.size.width >= 1100)
                    .frame(maxWidth: .infinity)
                if showChatColumn {
                    Rectangle().fill(Theme.Colors.gray100).frame(width: 1)
                    ChatView(isSheet: false)
                        .frame(width: Theme.Layout.chatWidth)
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showChatColumn)
            .overlay {
                if !wide {
                    SidebarDrawer(isOpen: $router.isSidebarDrawerOpen, width: min(320, geo.size.width * 0.86))
                }
            }
        }
        .background(Color.white)
        .sheet(isPresented: $router.isChatSheetOpen) {
            ChatView(isSheet: true)
                // The root's toasts are behind the sheet; show them here too,
                // above the composer, or a failed message would fail silently.
                .overlay { ToastOverlay().padding(.bottom, 64) }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $router.isNewLinkOpen) {
            NewLinkSheet()
                .presentationDetents([.height(300), .medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $router.isTourOpen, onDismiss: { Task { await app.markTourCompleted() } }) {
            WelcomeTourView()
                .presentationDetents([.large])
        }
        .aiConsentSheet(isPresented: $router.isAIConsentOpen)
        // `isPresenting` doesn't see the drawer, which is part of this view.
        .task(id: app.shouldOfferAIConsent && !router.isSidebarDrawerOpen) {
            while app.shouldOfferAIConsent, !router.isSidebarDrawerOpen {
                // Let the screen settle first.
                try? await Task.sleep(for: .seconds(0.8))
                guard !Task.isCancelled else { return }
                // Wait for any sheet, dialog or menu to close.
                if !Self.isPresenting { app.offerAIConsent() }
            }
        }
        .task {
            chat.onToolSuccess = { [store] tool in
                Task { @MainActor in
                    if AssistantTool.userInvalidating.contains(tool) { _ = try? await store.refreshUser() }
                    if AssistantTool.linksInvalidating.contains(tool) { store.invalidateAllLinks() }
                }
            }
            // The server stamped `lastLinkReviewAt`; refresh the cached user.
            chat.onLinkReviewStarted = { [store] in
                Task { @MainActor in _ = try? await store.refreshUser() }
            }
            if app.shouldShowTour {
                try? await Task.sleep(for: .seconds(0.8))
                router.isTourOpen = true
            }
        }
    }
}

/// Header + navigation stack.
private struct MainColumn: View {
    let isWide: Bool
    let showsChatToggle: Bool
    @Environment(Router.self) private var router
    @Environment(Store.self) private var store
    @Environment(FilterState.self) private var filters

    var body: some View {
        @Bindable var router = router
        VStack(spacing: 0) {
            HeaderView(isWide: isWide, showsChatToggle: showsChatToggle)
            NavigationStack(path: $router.path) {
                HomeView()
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: Route.self) { route in
                        destination(for: route)
                            .toolbar(.hidden, for: .navigationBar)
                    }
            }
            .background(Color.white)
        }
        .background(Color.white)
        // Re-fetch stale link lists when the user returns to the list.
        .onChange(of: router.path.isEmpty) { _, isHome in
            if isHome { Task { await store.fetchLinks(filters.query, force: store.isStale(filters.query)) } }
        }
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case let .linkDetail(id): LinkDetailView(linkId: id)
        case let .linkEdit(id): LinkEditView(linkId: id)
        case .graph: GraphView()
        case .account: AccountView()
        case .extensions: ExtensionsView()
        }
    }
}

/// Left drawer (Chakra `Drawer placement="left"`) for compact widths.
private struct SidebarDrawer: View {
    @Binding var isOpen: Bool
    let width: CGFloat
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ZStack(alignment: .leading) {
            if isOpen {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { isOpen = false }
                    .transition(.opacity)
                SidebarView(isDrawer: true)
                    .frame(width: width)
                    .background(Theme.Colors.gray50.ignoresSafeArea())
                    .offset(x: min(0, dragOffset))
                    .shadow(color: .black.opacity(0.2), radius: 12, x: 4, y: 0)
                    .gesture(
                        DragGesture()
                            .onChanged { v in dragOffset = v.translation.width }
                            .onEnded { v in
                                if v.translation.width < -width * 0.3 || v.predictedEndTranslation.width < -width {
                                    isOpen = false
                                }
                                dragOffset = 0
                            }
                    )
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: isOpen)
    }
}
