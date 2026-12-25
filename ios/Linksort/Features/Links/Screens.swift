import SwiftUI
import LinksortKit

/// `LoadingScreen.jsx`: skeletons shaped like the current view setting.
struct LoadingScreen: View {
    @Environment(FilterState.self) private var filters
    var columns: Int = 1

    var body: some View {
        Group {
            switch filters.view {
            case .condensed:
                VStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { _ in SkeletonView(cornerRadius: Theme.Radius.md).frame(height: 40) }
                }
            case .tall:
                VStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { _ in SkeletonView(cornerRadius: Theme.Radius.xl).frame(height: 80) }
                }
            case .tiles:
                let layout = columns >= 3 ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 24))
                layout {
                    ForEach(0..<3, id: \.self) { _ in SkeletonView(cornerRadius: Theme.Radius.xl).frame(height: Theme.Layout.tileHeight) }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: Theme.Layout.contentMaxWidth)
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Loading")
    }
}

/// Hushed-face illustration used by `ErrorScreen.jsx`, approximated with SF Symbols
/// in the web app's yellow.
struct ErrorIllustration: View {
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(hex: 0xFFE030), Color(hex: 0xFFB92E)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "face.dashed").font(.system(size: 40)).foregroundStyle(Color(hex: 0x3C2200).opacity(0.0))
            VStack(spacing: 10) {
                HStack(spacing: 18) {
                    Ellipse().fill(Color(hex: 0x512D00)).frame(width: 8, height: 12)
                    Ellipse().fill(Color(hex: 0x512D00)).frame(width: 8, height: 12)
                }
                Ellipse().fill(Color(hex: 0x512D00)).frame(width: 16, height: 16)
            }
            .offset(y: 4)
        }
        .frame(width: 80, height: 80)
        .accessibilityHidden(true)
    }
}

/// `ErrorScreen.jsx`
struct ErrorScreen: View {
    let error: APIError
    var onRetry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            ErrorIllustration().padding(.top, 32)
            Text("Whoops! We got an error.")
                .font(.lsHeadingMd)
                .foregroundStyle(Theme.Colors.gray800)
            Text(error.message)
                .font(.lsMonoSm)
                .foregroundStyle(Theme.Colors.gray600)
                .multilineTextAlignment(.center)
            Text(error.isNetworkFailure ? "Check your connection and try again." : "If the issue persists, you might try reloading the page.")
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
                .multilineTextAlignment(.center)
            if let onRetry {
                Button("Retry", action: onRetry).buttonStyle(.ls(.solid))
            }
        }
        .padding(16)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
    }
}

/// `NullScreen.jsx`: illustration + copy depending on the active filters.
struct NullScreen: View {
    /// The graph has links, but no tags or folders to connect them.
    var isGraphWithoutEdges = false

    @Environment(FilterState.self) private var filters
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        let folderName = store.folderName(filters.folderId)
        Group {
            if isGraphWithoutEdges {
                helper(image: "crystal-ball", heading: "Nothing to connect yet.", detail: "Move links into folders or add personal tags, and the graph will show how they connect.") { EmptyView() }
            } else if filters.isSearching {
                helper(image: "thinking-face", heading: "Nada.", detail: "We couldn't find anything.") {
                    Button("Clear search") { filters.clearSearch() }.buttonStyle(.ls(.solid))
                }
            } else if filters.page > 0 {
                helper(image: "beach", heading: "Zilch.", detail: "There don't seem to be any more links. You might want to go back a page.") {
                    Button("Go back") { filters.goToPrevPage() }.buttonStyle(.ls(.solid))
                }
            } else if filters.favorite {
                helper(image: "star", heading: "There isn't anything here...", detail: "It looks like you don't have any favorites with the current filters applied. Try changing the filters or favoriting an existing link.") { EmptyView() }
            } else if !folderName.isEmpty, folderName != "All" {
                helper(image: "crystal-ball", heading: "This folder is empty.", detail: "Can you see which links you'll add to this folder in the crystal ball?") { EmptyView() }
            } else if filters.isViewingTag || filters.isViewingUserTag {
                helper(image: "beach", heading: "Nope.", detail: "There don't seem to be any links here.") { EmptyView() }
            } else if filters.annotated {
                helper(image: "beach", heading: "Nothing written yet.", detail: "Open a link and jot a note in its Notebook, or select some text in an article to highlight it. Everything you write shows up here.") { EmptyView() }
            } else {
                helper(image: "waving-hand", heading: "Welcome!", detail: "To get started, tap the blue + button in the upper right to save your first link. You can also save links from any app with the Share Sheet, or from Safari with the Linksort extension.") {
                    VStack(spacing: 8) {
                        Button("Save a link") { router.isNewLinkOpen = true }.buttonStyle(.ls(.brand))
                        Button("Set up the Share & Safari extensions") { router.push(.extensions) }.buttonStyle(.ls(.solid))
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("null-screen")
    }

    private func helper<CTA: View>(image: String, heading: String, detail: String, @ViewBuilder cta: () -> CTA) -> some View {
        VStack(spacing: 16) {
            BundleImage(name: image)
                .scaledToFit()
                .frame(width: 80, height: 80)
                .padding(.top, 32)
                .accessibilityHidden(true)
            Text(heading)
                .font(.lsHeadingMd)
                .foregroundStyle(Theme.Colors.gray800)
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
                .multilineTextAlignment(.center)
            cta()
        }
        .padding(16)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
    }
}
