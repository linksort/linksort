import SwiftUI
import LinksortKit

/// `Home.jsx`: the link list with grouping, pagination and null/loading/error states.
struct HomeView: View {
    @Environment(Store.self) private var store
    @Environment(FilterState.self) private var filters
    @Environment(Router.self) private var router

    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var visitURL: URL?
    @State private var retryToken = 0

    private var query: LinkQuery { filters.query }
    /// `paddingX={[4, 4, 4, 4, 6]}`: 1rem on compact widths, 1.5rem with the sidebar.
    private var pagePadding: CGFloat { sizeClass == .regular ? 24 : 16 }

    var body: some View {
        GeometryReader { geo in
            let columns = tileColumns(for: geo.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    content(columns: columns)
                        .id("top")
                        .frame(maxWidth: Theme.Layout.contentMaxWidth)
                        .frame(maxWidth: .infinity)
                }
                .refreshable {
                    await store.fetchLinks(query, force: true)
                    _ = try? await store.refreshUser()
                }
                .onChange(of: query) { _, _ in
                    withAnimation { proxy.scrollTo("top", anchor: .top) }
                }
            }
        }
        .background(Color.white)
        // Every time the list is shown: links are also saved outside the app.
        // What is here stays up until the answer arrives.
        .task(id: query) {
            store.activeQuery = query
            await store.fetchLinks(query, force: true)
        }
        .task(id: retryToken) {
            if retryToken > 0 { await store.fetchLinks(query, force: true) }
        }
        .visitLink($visitURL)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home")
    }

    /// 1 column on phones, 2 on wider phones / iPad portrait, 3 on iPad landscape
    /// (web: base 1, ≥640 2, ≥1024 3).
    private func tileColumns(for width: CGFloat) -> Int {
        if width >= 1000 { return 3 }
        if width >= 640 { return 2 }
        return 1
    }

    @ViewBuilder
    private func content(columns: Int) -> some View {
        let status = store.status(for: query)
        let links = store.links(for: query)
        if let error = status.error, links == nil {
            ErrorScreen(error: error) { retryToken += 1 }
        } else if let links {
            if links.isEmpty, !status.isLoading {
                NullScreen()
            } else {
                list(links, columns: columns)
            }
        } else {
            LoadingScreen(columns: columns)
        }
    }

    private func list(_ links: [Link], columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(grouped(links), id: \.key) { group in
                VStack(alignment: .leading, spacing: 0) {
                    if let heading = group.heading {
                        Text(heading)
                            .font(filters.view == .condensed && !filters.annotated ? .lsHeadingSm : .lsHeadingMd)
                            .foregroundStyle(Theme.Colors.gray800)
                            .padding(.bottom, filters.view == .condensed && !filters.annotated ? 8 : 24)
                            .accessibilityAddTraits(.isHeader)
                    }
                    linkList(group.links, columns: columns)
                }
            }
            footer
        }
        .padding(.horizontal, pagePadding)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func linkList(_ links: [Link], columns: Int) -> some View {
        if filters.annotated {
            // Notes & highlights: one note card per link, stacked.
            LazyVStack(spacing: 16) {
                ForEach(Array(links.enumerated()), id: \.element.id) { idx, link in
                    LinkItemView(link: link, index: idx) { visitURL = $0 }
                }
            }
            .padding(.bottom, 56)
        } else {
            switch filters.view {
            case .tiles:
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24), count: columns), spacing: 24) {
                    ForEach(Array(links.enumerated()), id: \.element.id) { idx, link in
                        LinkItemView(link: link, index: idx) { visitURL = $0 }
                    }
                }
                .padding(.bottom, 64)
            case .condensed:
                LazyVStack(spacing: 0) {
                    ForEach(Array(links.enumerated()), id: \.element.id) { idx, link in
                        LinkItemView(link: link, index: idx) { visitURL = $0 }
                    }
                }
                .padding(.bottom, 24)
            case .tall:
                LazyVStack(spacing: 16) {
                    ForEach(Array(links.enumerated()), id: \.element.id) { idx, link in
                        LinkItemView(link: link, index: idx) { visitURL = $0 }
                    }
                }
                .padding(.bottom, 56)
            }
        }
    }

    /// "Previous" / "Next", or "Clear search" when searching.
    private var footer: some View {
        HStack(spacing: 8) {
            if filters.isSearching {
                Button("Clear search") { filters.clearSearch() }
                    .buttonStyle(.ls(.solid))
            } else {
                Button { filters.goToPrevPage() } label: {
                    LSLabel(title: "Previous", systemImage: "chevron.left", iconSize: 12)
                }
                .buttonStyle(.ls(.solid))
                .disabled(filters.page == 0)
                .accessibilityIdentifier("prev-page")
                Button { filters.goToNextPage() } label: {
                    LSLabel(title: "Next", systemImage: "chevron.right", iconSize: 12, trailing: true)
                }
                .buttonStyle(.ls(.solid))
                .disabled(!store.mayHaveNextPage(query))
                .accessibilityIdentifier("next-page")
            }
            Spacer()
            if store.status(for: query).isLoading {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.top, 8)
    }

    private struct LinkGroup {
        let key: String
        let heading: String?
        let links: [Link]
    }

    /// `linksBy(grouping, links)` — groups by calendar day with `EEEE d LLLL` headings.
    private func grouped(_ links: [Link]) -> [LinkGroup] {
        switch filters.group {
        case .none:
            return [LinkGroup(key: "all", heading: nil, links: links)]
        case .day:
            var order: [String] = []
            var buckets: [String: [Link]] = [:]
            var headings: [String: String] = [:]
            for link in links {
                let key = DateFormatting.dayKey(link.createdAt)
                if buckets[key] == nil {
                    order.append(key)
                    headings[key] = DateFormatting.heading(link.createdAt)
                }
                buckets[key, default: []].append(link)
            }
            return order.map { LinkGroup(key: $0, heading: headings[$0], links: buckets[$0] ?? []) }
        }
    }
}
