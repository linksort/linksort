import SwiftUI
import SafariServices
import LinksortKit

/// `Extensions.jsx`, adapted for iOS: how to enable the Safari extension and use
/// the Share Extension, plus the desktop browser store links.
struct ExtensionsView: View {
    @Environment(Router.self) private var router
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Browser Extension")
                    .font(.inter(Theme.Fonts.xxxl, weight: .medium, relativeTo: .title))
                    .foregroundStyle(Theme.Colors.gray800)
                    .accessibilityAddTraits(.isHeader)

                Text("Linksort's extensions let you save webpages to Linksort in one tap, right from Safari or any app's Share Sheet. Because you're signed in to this app, both are already signed in too.")
                    .font(.lsBody)
                    .foregroundStyle(Theme.Colors.gray800)

                instructionCard(
                    icon: "safari.fill",
                    title: "Safari extension",
                    steps: [
                        "Open the Settings app → Apps → Safari → Extensions (or Settings → Safari → Extensions).",
                        "Turn on Linksort and allow it on linksort.com (and other websites you want to save from).",
                        "In Safari, tap the puzzle-piece/\u{201C}aA\u{201D} button in the address bar and choose Linksort to save the current page.",
                    ],
                    action: ("Open Settings", { openURL(URL(string: UIApplication.openSettingsURLString)!) })
                )

                instructionCard(
                    icon: "square.and.arrow.up",
                    title: "Share Extension",
                    steps: [
                        "In any app, tap the Share button on a link or webpage.",
                        "Choose Linksort in the Share Sheet (tap \u{201C}More\u{201D} the first time to add it to your favorites).",
                        "The link is saved instantly, with its title and preview image.",
                    ],
                    action: nil
                )

                Text("On your computer, install the browser extension:")
                    .font(.lsBodyMedium)
                    .foregroundStyle(Theme.Colors.gray800)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { storeLinks }
                    VStack(alignment: .leading, spacing: 8) { storeLinks }
                }

                BundleImage(name: "extensions")
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
                    .accessibilityLabel("Screenshot of the Linksort browser extension")

                Button("Go back") { router.pop() }
                    .buttonStyle(.ls(.solid))
            }
            .padding(24)
            .frame(maxWidth: Theme.Layout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.white)
        .accessibilityIdentifier("extensions")
    }

    @ViewBuilder private var storeLinks: some View {
        StoreLink(name: "Chrome", image: "chrome-128x128", url: LinksortConfig.chromeStoreURL)
        StoreLink(name: "Brave", image: "brave-128x128", url: LinksortConfig.chromeStoreURL)
        StoreLink(name: "Firefox", image: "firefox-128x128", url: LinksortConfig.firefoxStoreURL)
        StoreLink(name: "Safari", image: "safari-128x128", url: LinksortConfig.safariBlogURL)
    }

    private func instructionCard(icon: String, title: String, steps: [String], action: (String, () -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Theme.Colors.brand500)
                Text(title).font(.lsHeadingSm).foregroundStyle(Theme.Colors.gray800)
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(idx + 1).").font(.lsSmSemibold).foregroundStyle(Theme.Colors.gray600)
                    Text(step).font(.lsSm).foregroundStyle(Theme.Colors.gray800)
                }
            }
            if let action {
                Button(action.0, action: action.1).buttonStyle(.ls(.brand, size: .sm))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.brand25)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.brand50, lineWidth: 1))
    }
}

/// `GetExtLink`
private struct StoreLink: View {
    let name: String
    let image: String
    let url: URL

    var body: some View {
        SwiftUI.Link(destination: url) {
            HStack(spacing: 8) {
                BundleImage(name: image).scaledToFit().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.lsBodySemibold).foregroundStyle(Theme.Colors.gray800)
                    Text("Version 0.1").font(.lsSm).foregroundStyle(Theme.Colors.gray800)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 8)
            .padding(.trailing, 24)
            .padding(.vertical, 8)
            .background(Theme.Colors.brand50)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .accessibilityLabel("Get the \(name) extension")
    }
}
