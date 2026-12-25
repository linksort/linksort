import SwiftUI
import LinksortKit

/// `UpgradePrompt.jsx`: a small card that says what Linksort Plus includes,
/// shown where an account without `feature` would have found it. It says
/// nothing about buying: no price, no button and no mention of the web
/// (App Review guideline 3.1.1).
struct PlusPrompt: View {
    let feature: UserFeature

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(feature.plusTitle)
                .font(.lsSmSemibold)
                .foregroundStyle(Theme.Colors.gray800)
                .accessibilityAddTraits(.isHeader)
            Text(feature.plusDescription)
                .font(.lsSm)
                .foregroundStyle(Theme.Colors.gray600)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.gray50)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.gray200, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plus-prompt")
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
