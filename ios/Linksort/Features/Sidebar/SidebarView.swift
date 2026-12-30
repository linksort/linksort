import SwiftUI
import LinksortKit

/// `Sidebar.jsx`: logo, the search field and filter controls, Folders /
/// Personal Tags / Auto Tags sections, and the footer mouse type. `gray.50`
/// background. In the mobile drawer every in-app navigation closes the drawer
/// (`onNavigate`).
struct SidebarView: View {
    let isDrawer: Bool

    @Environment(AppState.self) private var app
    @Environment(Router.self) private var router
    @Environment(Store.self) private var store
    @Environment(FilterState.self) private var filters

    @State private var isNewFolderOpen = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 28) {
                    filterControls
                    CollapsibleSection(title: "Folders") {
                        FolderTreeView(onNewFolder: { isNewFolderOpen = true })
                    }
                    CollapsibleSection(title: "Personal Tags") {
                        TagClusterView()
                    }
                    CollapsibleSection(title: "Auto Tags") {
                        TagTreeView()
                    }
                }
                .padding(.trailing, 8)
                Spacer(minLength: 40)
                MouseTypeView(alignment: .leading, font: .lsXs, color: Theme.Colors.gray600)
                    .padding(.trailing, 24)
                    .padding(.bottom, 16)
            }
            .padding(.leading, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.Colors.gray50)
        .sheet(isPresented: $isNewFolderOpen) {
            SidebarPromptSheet(placeholder: "My new folder", buttonText: "New folder") { name in
                Task {
                    do { try await store.createFolder(name: name) } catch { store.toasts.error(error) }
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Button {
                filters.resetAll()
                router.goHome()
            } label: {
                LogoView()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Linksort — home")
            Spacer()
            if isDrawer {
                LSIconButton(systemImage: "xmark", label: "Close navigation", variant: .ghost, size: .sm) {
                    router.isSidebarDrawerOpen = false
                }
                .padding(.trailing, 16)
            }
        }
        .frame(height: Theme.Layout.headerHeight)
        .padding(.bottom, 8)
    }

    /// Search, Sort, Group, Favorites, Notes & highlights, Graph.
    private var filterControls: some View {
        VStack(alignment: .leading, spacing: SidebarButton.rowGap) {
            SidebarSearchField(onNavigate: isDrawer ? { router.navigateFromSidebar() } : { router.popToRoot() })
            SidebarButton(title: "Sort by", detail: filters.sortDirectionLabel, systemImage: filters.sort == .newestFirst ? "arrow.down" : "arrow.up") {
                filters.toggleSort()
            }
            SidebarButton(title: "Group by", detail: filters.groupName, systemImage: "square.on.square") {
                filters.toggleGroup()
            }
            SidebarButton(title: "Favorites", systemImage: filters.favorite ? "star.fill" : "star", isActive: filters.favorite) {
                filters.toggleFavorites()
                router.navigateFromSidebar()
            }
            SidebarButton(title: "Notes & highlights", custom: .highlighter, isActive: filters.annotated) {
                filters.toggleAnnotations()
                router.navigateFromSidebar()
            }
            .accessibilityIdentifier("sidebar-notes")
            SidebarButton(title: "Graph", custom: .path(CustomIcon.graph), isActive: router.current == .graph) {
                if router.current != .graph { router.push(.graph) }
                if isDrawer { router.isSidebarDrawerOpen = false }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filter-controls")
    }
}

/// `SidebarSearchInput.jsx`: the always-visible search field at the top of the
/// filter group. The active filter (`?search=`) is the source of truth; local
/// state only diverges while typing. Return searches, × clears, Escape reverts.
struct SidebarSearchField: View {
    var onNavigate: (() -> Void)? = nil

    @Environment(FilterState.self) private var filters
    @State private var value = ""
    @FocusState private var focused: Bool

    private let fieldHeight: CGFloat = 32

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.Colors.gray600)
                .frame(width: 14)
                .padding(.leading, 8)
                .padding(.trailing, 10)
            TextField("Search", text: $value, prompt: Text("Search").font(.lsSidebar).foregroundStyle(Theme.Colors.gray600))
                .font(.lsSidebar)
                .foregroundStyle(Theme.Colors.gray800)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit { submit(value) }
                .onKeyPress(.escape) {
                    value = filters.search
                    focused = false
                    return .handled
                }
                .accessibilityLabel("Search links")
                .accessibilityIdentifier("sidebar-search")
            if !value.isEmpty {
                Button {
                    value = ""
                    if !filters.search.isEmpty { filters.setSearch("") }
                    focused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.Colors.gray600)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("sidebar-search-clear")
                .padding(.trailing, 4)
            } else {
                Color.clear.frame(width: 8, height: 1)
            }
        }
        .frame(height: fieldHeight)
        .background(Color.white)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(focused ? Theme.Colors.accent : Theme.Colors.gray200, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .padding(.leading, -SidebarButton.outdent)
        .onAppear { value = filters.search }
        // Follow the active filter: "Clear search", the logo, folder changes.
        .onChange(of: filters.search) { _, newValue in
            if !focused { value = newValue }
        }
    }

    private func submit(_ next: String) {
        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
        value = trimmed
        filters.setSearch(trimmed)
        focused = false
        onNavigate?()
    }
}

/// Icon slot of a sidebar button: an SF Symbol, SVG path data, or the
/// highlighter glyph.
enum SidebarIcon {
    case system(String)
    case path(String)
    case highlighter
}

/// `SidebarButton.jsx`: ghost button, 28pt, `sm` regular, `gray.800`, 14px icon,
/// `md` radius; `gray.100` when active.
struct SidebarButton: View {
    /// `SIDEBAR_ROW_GAP`: space between rows, for the stacks that hold them.
    static let rowGap: CGFloat = 2
    /// How far a row's background starts to the left of its icon's column.
    static let outdent: CGFloat = 8

    let title: String
    var detail: String? = nil
    var icon: SidebarIcon? = nil
    var isActive = false
    var isLoading = false
    var trailing: AnyView? = nil
    let action: () -> Void

    init(title: String, detail: String? = nil, systemImage: String? = nil, custom: SidebarIcon? = nil, isActive: Bool = false, isLoading: Bool = false, trailing: AnyView? = nil, action: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.icon = custom ?? systemImage.map { .system($0) }
        self.isActive = isActive
        self.isLoading = isLoading
        self.trailing = trailing
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    switch icon {
                    case let .system(name):
                        Image(systemName: name).font(.system(size: 13, weight: .semibold))
                    case let .path(d):
                        CustomIconView(d: d, size: 14)
                    case .highlighter:
                        HighlighterIcon(size: 14)
                    case .none:
                        EmptyView()
                    }
                }
                .frame(width: 14)
                HStack(spacing: 4) {
                    Text(title).font(.lsSidebar)
                    if let detail {
                        Text(detail).font(.lsSidebar).foregroundStyle(Theme.Colors.gray600)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                Spacer(minLength: 0)
                if isLoading { ProgressView().controlSize(.mini) }
                if let trailing { trailing }
            }
            .foregroundStyle(Theme.Colors.gray800)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isActive ? Theme.Colors.gray100 : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .buttonStyle(SidebarPressStyle())
        .padding(.leading, -SidebarButton.outdent)
        .accessibilityLabel(detail.map { "\(title) \($0)" } ?? title)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct SidebarPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.Colors.gray100 : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }
}

/// `SidebarCollapsableSection.jsx`: 0.6875rem semibold uppercase `gray.600`
/// header with a 16px chevron (points right when collapsed); state persisted.
struct CollapsibleSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var isOpen: Bool

    init(title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
        _isOpen = State(initialValue: FilterPersistence().isSectionOpen(title))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { isOpen.toggle() }
                FilterPersistence().setSectionOpen(title, isOpen)
            } label: {
                HStack {
                    Text(title.uppercased())
                        .font(.lsSidebarHeader)
                        .foregroundStyle(Theme.Colors.gray600)
                        .kerning(0.66)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Colors.gray500)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                        .animation(.easeInOut(duration: 0.15), value: isOpen)
                        .padding(.trailing, 24)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(isOpen ? "collapse" : "expand")")
            .accessibilityAddTraits(.isButton)
            if isOpen {
                content()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // Clips the rows as they slide, but not the outdented left edge of a
        // selected row's background.
        .padding(.leading, SidebarButton.outdent)
        .clipped()
        .padding(.leading, -SidebarButton.outdent)
    }
}

/// `SidebarPopover.jsx`: an input + brand button in a modal (New folder).
struct SidebarPromptSheet: View {
    let placeholder: String
    let buttonText: String
    let onSubmit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                TextField(placeholder, text: $text)
                    .font(.lsBody)
                    .foregroundStyle(Theme.Colors.gray800)
                    .textInputAutocapitalization(buttonText == "Search" ? .never : .sentences)
                    .autocorrectionDisabled(buttonText == "Search")
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .focused($focused)
                    .padding(.horizontal, 12)
                    .frame(height: Theme.Layout.buttonHeight)
                    .background(Color.white)
                    .overlay(
                        UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.md, bottomLeadingRadius: Theme.Radius.md)
                            .strokeBorder(focused ? Theme.Colors.accent : Theme.Colors.gray200, lineWidth: focused ? 2 : 1)
                    )
                    .accessibilityIdentifier("prompt-field")
                Button(buttonText, action: submit)
                    .buttonStyle(.ls(.brand, radius: 0))
                    .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: Theme.Radius.md, topTrailingRadius: Theme.Radius.md))
                    .accessibilityIdentifier("prompt-submit")
            }
            .padding(16)
            Spacer()
        }
        .presentationDetents([.height(120)])
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }

    private func submit() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        onSubmit(value)
        dismiss()
    }
}
