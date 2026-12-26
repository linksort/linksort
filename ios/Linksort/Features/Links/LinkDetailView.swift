import SwiftUI
import LinksortKit

/// `LinkView.jsx`: article-first link page — a 3rem sticky toolbar (hides on
/// scroll down) with the Notebook toggle, the meta row / title / cover / tags,
/// the Summary card (only when there is one, or one is being written; a small
/// Plus prompt when the account doesn't include summaries), the
/// article with the user's highlights, and the Notebook (a 20rem column on wide
/// layouts, a bottom sheet otherwise) holding the note and highlight cards.
struct LinkDetailView: View {
    let linkId: String

    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(FilterState.self) private var filters
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var visitURL: URL?
    @State private var scrollOffset: CGFloat = 0
    @State private var lastOffset: CGFloat = 0
    @State private var toolbarHidden = false
    @State private var isGeneratingSummary = false
    @State private var requestedSummary = false

    // Note (debounced autosave, no save on load).
    @State private var annotation = ""
    @State private var loadedAnnotation = false
    @State private var isSavingAnnotation = false
    @State private var saveTask: Task<Void, Never>?

    // Notebook visibility: the user's last choice wins on wide layouts;
    // otherwise it opens when there is already something written. The sheet is
    // always closed to begin with.
    @State private var notebookPref: Bool? = LinkDetailView.readNotebookPref()
    @State private var isNotebookSheetOpen = false

    // Highlights.
    @State private var bridge = ArticleBridge()
    @State private var articleHeight: CGFloat = 40
    @State private var orderedIds: [String] = []
    @State private var orphanedIds: Set<String> = []
    @State private var selection: (quote: HighlightQuote, rect: CGRect)?
    @State private var popover: (id: String, rect: CGRect)?
    @State private var editingHighlightId: String?
    @State private var isCreatingHighlight = false
    @State private var anchorY: CGFloat = 0
    @State private var handledPendingHighlight = false
    @State private var isAIConsentOpen = false
    @State private var isPaywallOpen = false

    private static let notebookPrefKey = "isNotebookVisible"

    private var link: Link? { store.link(id: linkId) }

    var body: some View {
        Group {
            if let link {
                detail(link)
            } else if let error = store.status(forLink: linkId).error {
                ErrorScreen(error: error) { Task { await store.fetchLink(id: linkId, force: true) } }
            } else {
                LoadingScreen()
            }
        }
        .background(Color.white)
        .task(id: linkId) {
            store.activeDetailId = linkId
            await store.fetchLink(id: linkId)
            if let l = store.link(id: linkId) {
                if !loadedAnnotation {
                    annotation = l.annotation
                    loadedAnnotation = true
                }
                await summarizeIfNeeded(l)
            }
        }
        .onChange(of: store.access(to: .summaries)) { _, access in
            // The account got Plus or allowed AI while the page was open.
            if access == .allowed, let link { Task { await summarizeIfNeeded(link) } }
        }
        .onChange(of: annotation) { _, newValue in
            guard loadedAnnotation else { return }
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let current = store.link(id: linkId), current.annotation != newValue else { return }
                isSavingAnnotation = true
                try? await store.saveAnnotation(linkId: linkId, newValue)
                isSavingAnnotation = false
            }
        }
        .onDisappear {
            if store.activeDetailId == linkId { store.activeDetailId = nil }
            router.detailScrollOffset = 0
            // Flush any pending note edits.
            if loadedAnnotation, let current = store.link(id: linkId), current.annotation != annotation {
                saveTask?.cancel()
                let value = annotation
                Task { try? await store.saveAnnotation(linkId: linkId, value) }
            }
        }
        .visitLink($visitURL)
        .aiConsentSheet(isPresented: $isAIConsentOpen)
        .paywallSheet(isPresented: $isPaywallOpen)
    }

    /// Asks for a missing summary once per visit, and never for an account
    /// that doesn't include summaries or hasn't allowed AI.
    private func summarizeIfNeeded(_ link: Link) async {
        guard store.access(to: .summaries) == .allowed, !link.isSummarized, !requestedSummary else { return }
        requestedSummary = true
        isGeneratingSummary = true
        await store.summarize(linkId: linkId)
        isGeneratingSummary = false
        // Refused for want of Plus or consent: ask again once that changes.
        if store.link(id: linkId)?.isSummarized == false { requestedSummary = false }
    }

    // MARK: - Derived state

    /// A link that could have a summary but has none, on an account that
    /// doesn't include them or hasn't allowed AI. `isSummarized` is also true
    /// for a link with too little text to summarize, where neither would help.
    private func showsSummaryPrompt(_ link: Link) -> Bool {
        !link.isSummarized && (store.access(to: .summaries) != .allowed || store.refusedSummaries.contains(link.id))
    }

    private var isCompact: Bool { sizeClass != .regular }

    /// Highlights in document order (orphans last, in creation order).
    private func orderedHighlights(_ link: Link) -> [Highlight] {
        let byId = Dictionary(uniqueKeysWithValues: link.highlights.map { ($0.id, $0) })
        var out: [Highlight] = []
        var seen: Set<String> = []
        for id in orderedIds { if let h = byId[id] { out.append(h); seen.insert(id) } }
        for h in link.highlights where !seen.contains(h.id) { out.append(h) }
        return out
    }

    private func notebookCount(_ link: Link) -> Int {
        link.highlights.count + (annotation.isEmpty ? 0 : 1)
    }

    private func isNotebookOpen(_ link: Link, wide: Bool) -> Bool {
        wide ? (notebookPref ?? link.isAnnotated) : isNotebookSheetOpen
    }

    private static func readNotebookPref() -> Bool? {
        UserDefaults.standard.object(forKey: notebookPrefKey) as? Bool
    }

    private func setNotebookPref(_ value: Bool) {
        notebookPref = value
        UserDefaults.standard.set(value, forKey: Self.notebookPrefKey)
    }

    // MARK: - Body

    private func detail(_ link: Link) -> some View {
        GeometryReader { geo in
            // The Notebook is a column when the content column can spare 20rem
            // and still leave the article room (web: viewport ≥ 64rem, i.e. a
            // 46rem column next to the sidebar); otherwise a bottom sheet.
            let wide = geo.size.width >= 720
            let notebookOpen = isNotebookOpen(link, wide: wide)
            HStack(spacing: 0) {
                article(link, wide: wide, notebookOpen: notebookOpen)
                    .frame(maxWidth: .infinity)
                if wide && notebookOpen {
                    Rectangle().fill(Theme.Colors.gray100).frame(width: 1)
                    notebook(link, inSheet: false)
                        .frame(width: Theme.Layout.notebookWidth)
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: notebookOpen)
            .sheet(isPresented: $isNotebookSheetOpen) {
                notebook(link, inSheet: true)
                    .presentationDetents([.fraction(0.75), .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private func article(_ link: Link, wide: Bool, notebookOpen: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Color.clear.frame(height: 32) // room for the sticky toolbar

                    titleBlock(link)

                    if !link.image.isEmpty {
                        CoverImageView(link: link, showSkeletonFallback: true)
                            .frame(height: isCompact ? Theme.Layout.detailCoverHeightCompact : Theme.Layout.detailCoverHeight)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.gray100, lineWidth: 1))
                    }

                    tags(link)

                    if (link.isSummarized && !link.summary.isEmpty) || isGeneratingSummary {
                        summaryCard(link)
                    } else if showsSummaryPrompt(link) {
                        let access = store.access(to: .summaries)
                        if access == .unanswered || access == .declined {
                            AIConsentPrompt(feature: .summaries, access: access) { isAIConsentOpen = true }
                        } else {
                            PlusPrompt(feature: .summaries) { isPaywallOpen = true }
                        }
                    }

                    articleSection(link)
                        .padding(.bottom, 64)
                }
                .padding(.horizontal, isCompact ? 16 : 24)
                .padding(.top, 24)
                .frame(maxWidth: Theme.Layout.detailMaxWidth, alignment: .leading)
                .frame(maxWidth: Theme.Layout.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ScrollOffsetKey.self, value: -geo.frame(in: .named("detailScroll")).minY)
                    }
                )
            }
            .coordinateSpace(name: "detailScroll")
            .onPreferenceChange(ScrollOffsetKey.self) { value in handleScroll(value) }
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .top) { toolbar(link, notebookOpen: notebookOpen, wide: wide) }
            .onAppear { wire(proxy: proxy, wide: wide) }
            .onChange(of: wide) { _, nowWide in
                wire(proxy: proxy, wide: nowWide)
                // Rotating into the column layout: the sheet must not linger.
                if nowWide { isNotebookSheetOpen = false }
            }
        }
    }

    private func handleScroll(_ value: CGFloat) {
        scrollOffset = value
        router.detailScrollOffset = value
        let delta = value - lastOffset
        if abs(delta) > 6 {
            withAnimation(.easeInOut(duration: 0.2)) {
                toolbarHidden = delta > 0 && value > 100
            }
            lastOffset = value
        }
        if popover != nil { closePopover() }
        if selection != nil, abs(delta) > 40 { selection = nil }
    }

    // MARK: - Toolbar

    private func toolbar(_ link: Link, notebookOpen: Bool, wide: Bool) -> some View {
        // Labeled Edit / Visit when they fit (the web's `sm` labeled controls);
        // icon-only on narrow phones so the Notebook toggle keeps its label.
        ViewThatFits(in: .horizontal) {
            toolbarRow(link, notebookOpen: notebookOpen, wide: wide, labeled: true)
            toolbarRow(link, notebookOpen: notebookOpen, wide: wide, labeled: false)
        }
        .padding(.horizontal, isCompact ? 16 : 24)
        .frame(height: Theme.Layout.toolbarHeight)
        .frame(maxWidth: Theme.Layout.contentMaxWidth)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }
        .offset(y: toolbarHidden ? -(Theme.Layout.toolbarHeight + 16) : 0)
    }

    private func toolbarRow(_ link: Link, notebookOpen: Bool, wide: Bool, labeled: Bool) -> some View {
        HStack(spacing: 8) {
            LSIconButton(systemImage: "arrow.left", label: "Back", size: .sm) { router.pop() }
            if labeled {
                Button { router.replace(with: .linkEdit(link.id)) } label: {
                    LSLabel(title: "Edit", systemImage: "square.and.pencil", iconSize: 12)
                }
                .buttonStyle(.ls(.solid, size: .sm))
                Button {
                    if let url = URLExtraction.webURL(from: URL(string: link.url)) { visitURL = url }
                } label: {
                    LSLabel(title: "Visit", systemImage: "arrow.up.right.square", iconSize: 12)
                }
                .buttonStyle(.ls(.solid, size: .sm))
            } else {
                LSIconButton(systemImage: "square.and.pencil", label: "Edit", size: .sm) { router.replace(with: .linkEdit(link.id)) }
                LSIconButton(systemImage: "arrow.up.right.square", label: "Visit", size: .sm) {
                    if let url = URLExtraction.webURL(from: URL(string: link.url)) { visitURL = url }
                }
            }
            LinkControlsMenu(link: link) {
                CustomIconView(d: CustomIcon.dotsVertical, size: 14)
                    .foregroundStyle(Theme.Colors.gray800)
                    .frame(width: Theme.Layout.buttonHeightSm, height: Theme.Layout.buttonHeightSm)
                    .background(Theme.Colors.gray100)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            }
            .accessibilityLabel("More actions")
            Spacer(minLength: 8)
            Button {
                toggleNotebook(link, wide: wide)
            } label: {
                HStack(spacing: 6) {
                    HighlighterIcon(size: 12)
                    Text("Notebook")
                    if notebookCount(link) > 0 {
                        Text("· \(notebookCount(link))")
                            .font(.lsSm)
                            .foregroundStyle(Theme.Colors.gray600)
                    }
                }
                .fixedSize()
            }
            .buttonStyle(.ls(notebookOpen ? .solidActive : .solid, size: .sm))
            .accessibilityLabel(notebookOpen ? "Hide notebook" : "Show notebook")
            .accessibilityValue(notebookCount(link) > 0 ? "\(notebookCount(link)) items" : "")
            .accessibilityIdentifier("toggle-notebook")
        }
    }

    private func toggleNotebook(_ link: Link, wide: Bool) {
        if wide {
            setNotebookPref(!isNotebookOpen(link, wide: true))
        } else {
            isNotebookSheetOpen.toggle()
        }
    }

    private func openNotebook(wide: Bool) {
        if wide { setNotebookPref(true) } else { isNotebookSheetOpen = true }
    }

    // MARK: - Title block, tags, summary

    private func titleBlock(_ link: Link) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                FaviconView(favicon: link.favicon, size: 16)
                Text(link.site)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Text("·").foregroundStyle(Theme.Colors.gray400).accessibilityHidden(true)
                Text("Saved \(isCompact ? DateFormatting.shortDate(link.createdAt) : DateFormatting.atTimeOnDate(link.createdAt))")
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel("Saved \(DateFormatting.atTimeOnDate(link.createdAt))")
                    .accessibilityIdentifier("saved-at")
            }
            .font(.lsSm)
            .foregroundStyle(Theme.Colors.gray700)
            Text(link.displayTitle)
                .font(isCompact ? .lsPageTitleCompact : .lsPageTitle)
                .kerning(isCompact ? -0.48 : -0.6)
                .lineSpacing(2)
                .foregroundStyle(Theme.Colors.gray800)
                .accessibilityAddTraits(.isHeader)
                .textSelection(.enabled)
        }
    }

    /// Personal tags first (editable), then the auto tags as chips with `→`
    /// separators, all in one wrap at a single 2rem height.
    private func tags(_ link: Link) -> some View {
        InlineTagEditor(link: link) {
            ForEach(link.tagDetails, id: \.path) { detail in
                Button {
                    filters.goToTag(detail.filterPath)
                    router.popToRoot()
                } label: {
                    TagChip(text: detail.displayLabel.replacingOccurrences(of: " -> ", with: " → "), cornerRadius: Theme.Radius.lg, semibold: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Auto tag \(detail.displayLabel)")
            }
        }
    }

    private func summaryCard(_ link: Link) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Summary")
                    .font(.lsSmSemibold)
                    .foregroundStyle(Theme.Colors.gray800)
                    .accessibilityAddTraits(.isHeader)
                if isGeneratingSummary {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).tint(Theme.Colors.brand500)
                        Text("Writing…").font(.lsXs).foregroundStyle(Theme.Colors.gray600)
                    }
                }
            }
            if link.isSummarized, !link.summary.isEmpty {
                HTMLContentView(html: link.summary, sansSerif: true, oneRem: true)
            } else {
                Text("The assistant is reading this link.")
                    .font(.lsSm)
                    .foregroundStyle(Theme.Colors.gray600)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.gray50)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.gray200, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("summary-card")
    }

    // MARK: - Article

    @ViewBuilder
    private func articleSection(_ link: Link) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Article")
                .font(.lsSmSemibold)
                .foregroundStyle(Theme.Colors.gray800)
                .accessibilityAddTraits(.isHeader)
            if link.hasArticle {
                articleBody(link)
                    .frame(maxWidth: Theme.Layout.proseMaxWidth, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("We couldn't read this page's text, so there's nothing to show here yet.")
                        .font(.lsBody)
                        .foregroundStyle(Theme.Colors.gray600)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open the original") {
                        if let url = URLExtraction.webURL(from: URL(string: link.url)) { visitURL = url }
                    }
                    .font(.lsBodySemibold)
                    .foregroundStyle(Theme.Colors.brand500)
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: Theme.Layout.proseMaxWidth, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func articleBody(_ link: Link) -> some View {
        let scale = HTMLContentView.fontScale(for: dynamicTypeSize)
        let html = link.hasCorpus
            ? HTMLUtilities.proseDocument(fragment: HTMLUtilities.stripDocumentWrappers(link.corpus), fontScale: scale, highlightable: true)
            : HTMLUtilities.proseDocument(fragment: HTMLUtilities.escape(link.description), fontScale: scale, highlightable: true, plain: true)
        return ArticleWebView(
            html: html,
            highlights: link.highlights,
            bridge: bridge,
            height: $articleHeight,
            onOpenURL: { visitURL = $0 },
            onHighlightAction: { withNote in Task { await createHighlight(link, withNote: withNote, fromMenu: true) } }
        )
        .frame(height: articleHeight)
        // A 1pt anchor the scroll view can bring to the centre when jumping to a mark.
        .overlay(alignment: .top) {
            Color.clear.frame(height: 1).padding(.top, anchorY).id("highlight-anchor").allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { geo in
                if let selection {
                    SelectionPill(isBusy: isCreatingHighlight) {
                        Task { await createHighlight(link, withNote: false, fromMenu: false) }
                    } onHighlightWithNote: {
                        Task { await createHighlight(link, withNote: true, fromMenu: false) }
                    }
                    .fixedSize()
                    .position(anchored(selection.rect, below: true, in: geo.size, estimatedWidth: 260, height: 40))
                    .transition(.opacity)
                }
                if let popover, let h = link.highlights.first(where: { $0.id == popover.id }) {
                    HighlightPopoverView(highlight: h) {
                        startEditingHighlight(h.id, link: link)
                    } onRemove: {
                        Task { await removeHighlight(h.id) }
                    } onClose: {
                        closePopover()
                    }
                    .fixedSize()
                    .position(anchored(popover.rect, below: true, in: geo.size, estimatedWidth: min(352, geo.size.width - 16), height: 96))
                    .transition(.opacity)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: selection?.rect)
        .animation(.easeOut(duration: 0.15), value: popover?.rect)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("article-body")
    }

    /// Centres a floating surface under (or above) a rect, kept inside the
    /// article's width.
    private func anchored(_ rect: CGRect, below: Bool, in size: CGSize, estimatedWidth: CGFloat, height: CGFloat) -> CGPoint {
        let half = estimatedWidth / 2
        let x = min(max(rect.midX, half + 4), max(half + 4, size.width - half - 4))
        let y = below ? rect.maxY + 8 + height / 2 : rect.minY - 8 - height / 2
        return CGPoint(x: x, y: y)
    }

    // MARK: - Highlight actions

    /// Connects the bridge callbacks to this view's state. Re-run when the
    /// layout mode changes so the closures capture the current `wide`.
    private func wire(proxy: ScrollViewProxy, wide: Bool) {
        jumpProxy = proxy
        isWideLayout = wide
        bridge.onApplied = { ordered, orphaned in
            orderedIds = ordered
            orphanedIds = Set(orphaned)
            handlePendingHighlight(proxy: proxy, wide: wide)
        }
        bridge.onSelection = { quote, rect in
            if let quote, let rect {
                selection = (quote, rect)
                popover = nil
            } else {
                selection = nil
            }
        }
        bridge.onMarkTap = { id, rect in
            selection = nil
            popover = (id, rect)
            Task { await bridge.setActive(id) }
        }
    }

    /// `/links/{id}#h={highlightId}`: scroll to the highlight once it is on the page.
    private func handlePendingHighlight(proxy: ScrollViewProxy, wide: Bool) {
        guard !handledPendingHighlight, let id = router.pendingHighlightId, orderedIds.contains(id) else { return }
        handledPendingHighlight = true
        router.pendingHighlightId = nil
        if wide { setNotebookPref(true) }
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            await scrollToHighlight(id, proxy: proxy)
        }
    }

    private func scrollToHighlight(_ id: String, proxy: ScrollViewProxy) async {
        guard let rect = await bridge.markRect(id) else { return }
        anchorY = rect.midY
        try? await Task.sleep(for: .milliseconds(30))
        withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("highlight-anchor", anchor: .center) }
        await bridge.flash(id)
    }

    private func createHighlight(_ link: Link, withNote: Bool, fromMenu: Bool) async {
        guard !isCreatingHighlight else { return }
        var quote = selection?.quote
        if quote == nil || fromMenu {
            quote = await bridge.describeSelection() ?? quote
        }
        guard let quote, !quote.exact.isEmpty else { return }
        isCreatingHighlight = true
        selection = nil
        await bridge.paintPending(quote)
        await bridge.clearSelection()
        do {
            let created = try await store.createHighlight(linkId: link.id, quote: quote)
            if withNote, let created {
                startEditingHighlight(created.id, link: link)
            }
        } catch {
            // The store toasted; the next apply() removes the pending mark.
            if let current = store.link(id: link.id) { await bridge.apply(current.highlights) }
        }
        isCreatingHighlight = false
    }

    private func startEditingHighlight(_ id: String, link: Link) {
        closePopover()
        editingHighlightId = id
        openNotebook(wide: isWideLayout)
    }

    private func removeHighlight(_ id: String) async {
        closePopover()
        if editingHighlightId == id { editingHighlightId = nil }
        try? await store.removeHighlight(linkId: linkId, highlightId: id)
    }

    private func closePopover() {
        guard popover != nil else { return }
        popover = nil
        Task { await bridge.setActive(nil) }
    }

    // MARK: - Notebook

    private func notebook(_ link: Link, inSheet: Bool) -> some View {
        NotebookPanel(
            annotation: $annotation,
            isSavingAnnotation: isSavingAnnotation,
            highlights: orderedHighlights(link),
            orphanedIds: orphanedIds,
            activeHighlightId: popover?.id,
            editingHighlightId: editingHighlightId,
            hasArticle: link.hasArticle,
            onJump: { id in
                if inSheet {
                    isNotebookSheetOpen = false
                    // The sheet must close before the article can scroll.
                    pendingJump = id
                } else {
                    jump(id)
                }
            },
            onStartEdit: { id in startEditingHighlight(id, link: link) },
            onSaveNote: { id, note in
                Task { try? await store.updateHighlightNote(linkId: link.id, highlightId: id, note: note) }
            },
            onRemove: { id in Task { await removeHighlight(id) } },
            onClose: inSheet ? { isNotebookSheetOpen = false } : nil
        )
        .onChange(of: isNotebookSheetOpen) { _, open in
            if !open, let id = pendingJump {
                pendingJump = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    jump(id)
                }
            }
        }
    }

    @State private var pendingJump: String?
    @State private var jumpProxy: ScrollViewProxy?
    /// Whether the Notebook is a column (set by `wire`, which runs per layout mode).
    @State private var isWideLayout = false

    private func jump(_ id: String) {
        guard let proxy = jumpProxy else { return }
        Task { await scrollToHighlight(id, proxy: proxy) }
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
