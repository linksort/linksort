import SwiftUI
import LinksortKit

/// Asks whether Linksort may use AI for this account, and says who receives
/// what. The claims follow the privacy policy (`splash/content/pages/privacy*.md`)
/// and the server (`assistant/`, `analyze/`): change them together.
///
/// Closing the sheet answers nothing: AI stays off in the app and the
/// extensions, and the question comes back at the next launch.
struct AIConsentView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var app
    @Environment(Store.self) private var store
    @State private var submitting: Bool?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Use AI in Linksort?")
                        .font(.lsHeadingLg)
                        .foregroundStyle(Theme.Colors.gray800)
                        .accessibilityAddTraits(.isHeader)
                    paragraph("Your account includes AI features. They send some of your data to two companies, so we ask first.")
                    item("AWS Bedrock (Amazon)", "Runs the assistant, link reviews and summaries. It can receive your first name, chat messages, folders and saved links, with their page text, notes and highlights.")
                    item("Google Cloud", "Picks auto tags for the links you save. It receives the text of the page.")
                    LSDivider()
                    item("Reading pages stays on either way", "When you save a link, Linksort reads the page. If it can't, Context.dev, String or Diffbot may read it for us, and Iframely looks up its title, description and image. They receive the address of the page. Reading a page isn't an AI feature.")
                    LSDivider()
                    paragraph("Your answer applies to the app and the web. You can change it under Account in either one. If you don't allow AI, everything else keeps working.")
                    SwiftUI.Link("Privacy policy", destination: LinksortConfig.privacyURL)
                        .font(.lsSm)
                        .foregroundStyle(Theme.Colors.brand500)
                }
                .padding(24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 12) {
                if let error {
                    Text(error)
                        .font(.lsSm)
                        .foregroundStyle(Theme.Colors.red800)
                        .accessibilityIdentifier("ai-consent-error")
                }
                answerButton("Allow", allowed: true, variant: .brand)
                answerButton("Don't allow", allowed: false, variant: .solid)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: 560)
            .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }
        }
        .background(Color.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-consent")
        .onAppear { app.noteAIConsentShown() }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.lsBody)
            .foregroundStyle(Theme.Colors.gray800)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func item(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.lsSmSemibold).foregroundStyle(Theme.Colors.gray800)
            Text(text).font(.lsSm).foregroundStyle(Theme.Colors.gray600)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func answerButton(_ title: String, allowed: Bool, variant: LSButtonVariant) -> some View {
        Button { answer(allowed) } label: {
            if submitting == allowed { ProgressView().tint(allowed ? Color.white : Theme.Colors.gray600) } else { Text(title) }
        }
        .buttonStyle(.ls(variant, fullWidth: true))
        .disabled(submitting != nil)
        .accessibilityIdentifier(allowed ? "ai-consent-allow" : "ai-consent-dont-allow")
    }

    private func answer(_ allowed: Bool) {
        submitting = allowed
        error = nil
        Task {
            do {
                try await store.setAIConsent(allowed: allowed)
                dismiss()
            } catch {
                self.error = "We couldn't save your answer. Please try again."
            }
            submitting = nil
        }
    }
}

/// Stands where an AI feature would be while the account hasn't allowed AI.
struct AIConsentPrompt: View {
    let feature: UserFeature
    let access: AIAccess
    let review: () -> Void

    var body: some View {
        FeatureCard(
            title: access == .declined ? "AI is turned off" : feature.plusTitle,
            text: access == .declined ? feature.declinedDescription : "\(feature.unansweredDescription) First, see what is sent and to whom."
        ) {
            Button(access == .declined ? "Turn on AI" : "Review and choose", action: review)
                .buttonStyle(.ls(.solid, size: .sm, wraps: true))
                .accessibilityIdentifier("ai-consent-review")
        }
        .accessibilityIdentifier("ai-consent-prompt")
    }
}

extension View {
    func aiConsentSheet(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) {
            AIConsentView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}

private extension UserFeature {
    var unansweredDescription: String {
        switch self {
        case .assistant: return "Your account includes an AI assistant that answers questions about your links and organizes them."
        case .autoTags: return "Your account includes automatic tagging."
        case .summaries: return "Your account includes AI summaries of the links you save."
        }
    }

    var declinedDescription: String {
        switch self {
        case .assistant: return "The assistant and link reviews are off for this account."
        case .autoTags: return AIAccess.autoTagsDeclined
        case .summaries: return "New summaries are off for this account."
        }
    }
}

extension AIAccess {
    fileprivate static let autoTagsDeclined = "AI is turned off for this account, so new links aren't auto-tagged."

    /// Why new links get no auto tags; `nil` when they do.
    var noAutoTagsReason: String? {
        switch self {
        case .allowed: return nil
        case .needsPlus: return UserFeature.autoTags.plusDescription
        case .unanswered: return "New links get auto tags once you allow AI in Account."
        case .declined: return AIAccess.autoTagsDeclined
        }
    }
}
