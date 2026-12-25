import SwiftUI
import LinksortKit

enum AuthScreen: Hashable {
    case signIn, signUp, forgotPassword, forgotPasswordSent
}

/// `AuthLayout.jsx`: logo header with nav, centered content, footer mouse type.
/// Linksort uses only its own accounts, so the sign-up form does not need Sign
/// in with Apple (Guideline 4.8 is about third-party and social logins).
struct AuthFlowView: View {
    @State private var screen: AuthScreen = .signIn
    /// Shared by the forms and the header, so the header can't replace a form
    /// that is waiting for an answer with a new one.
    @State private var isBusy = false
    @Environment(AppState.self) private var app

    private static let noticeID = "signed-out-notice"

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        header
                        Spacer(minLength: 24)
                        // In the page, not over it: at the largest text sizes
                        // the notice grows and the form scrolls below it.
                        if let reason = app.signedOutReason {
                            SignedOutNotice(text: reason)
                                .frame(maxWidth: Theme.Layout.authFormMaxWidth)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 16)
                                .transition(.opacity)
                                .id(AuthFlowView.noticeID)
                        }
                        Group {
                            switch screen {
                            case .signIn: SignInView(screen: $screen, isBusy: $isBusy)
                            case .signUp: SignUpView(screen: $screen, isBusy: $isBusy)
                            case .forgotPassword: ForgotPasswordView(screen: $screen, isBusy: $isBusy)
                            case .forgotPasswordSent: ForgotPasswordSentView(screen: $screen)
                            }
                        }
                        .frame(maxWidth: Theme.Layout.authFormMaxWidth)
                        .padding(.horizontal, 16)
                        .id(screen)
                        .transition(.opacity)
                        Spacer(minLength: 24)
                        footer
                    }
                    .frame(minHeight: geo.size.height)
                    .frame(maxWidth: 1280)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                // The page scrolls behind the status bar; keep its text from
                // showing through the clock.
                .overlay(alignment: .top) {
                    Color.white.ignoresSafeArea(edges: .top).frame(height: 0)
                }
                // The notice can appear without anything else on screen
                // changing (a refused sign-in), and it sits above the form
                // that was just being typed in, which the keyboard may have
                // scrolled up. Make sure it is seen: bring it into view and
                // tell VoiceOver.
                .onChange(of: app.signedOutReason, initial: true) { _, reason in
                    guard let reason else { return }
                    withAnimation { proxy.scrollTo(AuthFlowView.noticeID, anchor: .top) }
                    AccessibilityNotification.Announcement(reason).post()
                }
            }
        }
        .background(Color.white)
        .animation(.easeInOut(duration: 0.15), value: screen)
        .animation(.easeInOut(duration: 0.15), value: app.signedOutReason)
    }

    private var header: some View {
        HStack {
            LogoView()
            Spacer()
            HStack(spacing: 4) {
                SwiftUI.Link("Blog", destination: LinksortConfig.blogURL)
                    .buttonStyle(.ls(.ghost))
                    .font(.lsBodyMedium)
                    .foregroundStyle(Theme.Colors.gray800)
                Button(screen == .signIn ? "Sign up" : "Sign in") { screen = screen == .signIn ? .signUp : .signIn }
                    .buttonStyle(.ls(.ghost))
                    .disabled(isBusy)
            }
        }
        .frame(height: Theme.Layout.headerHeight)
    }

    private var footer: some View {
        MouseTypeView(alignment: .center)
            .frame(height: 128)
    }
}

/// Why the app is showing the sign-in screen (`AppState.signedOutReason`): a
/// quiet bordered note above the form, read by VoiceOver as one element.
struct SignedOutNotice: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Theme.Colors.gray600)
            Text(text)
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.gray50)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.Colors.gray200, lineWidth: 1))
        // One element that reads as the message itself.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier("signed-out-reason")
    }
}

/// `MouseType.jsx`
struct MouseTypeView: View {
    var alignment: TextAlignment = .center
    var font: Font = .lsBody
    var color: Color = Theme.Colors.gray800

    private var year: Int { Calendar.current.component(.year, from: Date()) }

    var body: some View {
        Text(.init("Copyright © \(String(year)) Linksort LLC · [Terms of service](\(LinksortConfig.termsURL.absoluteString)) · [Privacy policy](\(LinksortConfig.privacyURL.absoluteString)) · [RSS](\(LinksortConfig.rssURL.absoluteString))"))
            .font(font)
            .foregroundStyle(color)
            .tint(color)
            .multilineTextAlignment(alignment)
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
    }
}

/// `FloatingPill.jsx`: rounded 24pt card with a soft shadow.
struct FloatingPill<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xxxl, style: .continuous))
            .shadow(color: Theme.Shadow.pillColor, radius: Theme.Shadow.pillRadius, x: 0, y: 0)
    }
}

/// Form heading (`Heading fontSize="3xl"`).
struct AuthHeading: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.lsHeadingXl)
            .foregroundStyle(Theme.Colors.gray800)
            .padding(.bottom, 24)
    }
}

/// Submit button with loading state.
struct SubmitButton: View {
    let title: String
    var isLoading: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(isLoading ? 0 : 1)
                if isLoading { ProgressView().tint(.white) }
            }
        }
        .buttonStyle(.ls(.brand, fullWidth: true))
        .disabled(isLoading)
    }
}
