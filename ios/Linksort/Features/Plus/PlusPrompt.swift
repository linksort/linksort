import SwiftUI
import LinksortKit

/// `UpgradePrompt.jsx`: a small card that says what Linksort Plus includes,
/// shown where an account without `feature` would have found it. The button
/// opens the paywall, and is only there while Plus can be bought in the App
/// Store. It never mentions the web (App Review guideline 3.1.1).
struct PlusPrompt: View {
    let feature: UserFeature
    @Environment(PlusPurchases.self) private var purchases
    @State private var isPaywallOpen = false

    static let buttonTitle = "Get Linksort Plus"

    var body: some View {
        FeatureCard(title: feature.plusTitle, text: feature.plusDescription) {
            if purchases.offer != nil {
                Button(PlusPrompt.buttonTitle) { isPaywallOpen = true }
                    .buttonStyle(.ls(.solid, size: .sm, wraps: true))
                    .accessibilityIdentifier("open-paywall")
            }
        }
        .accessibilityIdentifier("plus-prompt")
        .onAppear { purchases.loadOffer() }
        .paywallSheet(isPresented: $isPaywallOpen)
    }
}

/// The card shared by `PlusPrompt` and `AIConsentPrompt`.
struct FeatureCard<Action: View>: View {
    let title: String
    let text: String
    @ViewBuilder let action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.lsSmSemibold)
                .foregroundStyle(Theme.Colors.gray800)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.lsSm)
                .foregroundStyle(Theme.Colors.gray600)
                .fixedSize(horizontal: false, vertical: true)
            action
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.gray50)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.gray200, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

extension UserFeature {
    var plusTitle: String {
        switch self {
        case .assistant: return "AI assistant"
        case .autoTags: return "Auto tags"
        case .summaries: return "Summary"
        }
    }

    var plusDescription: String {
        switch self {
        case .assistant: return "Linksort Plus includes an AI assistant that answers questions about your links, organizes them into folders, and reviews new ones for you."
        case .autoTags: return "Linksort Plus includes automatic tagging."
        case .summaries: return "Linksort Plus includes AI summaries of the links you save."
        }
    }
}
