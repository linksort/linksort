import SwiftUI
import LinksortKit

enum AuthScreen: Hashable {
    case signIn, forgotPassword, forgotPasswordSent
}

/// `AuthLayout.jsx`: logo header with nav, centered content, footer mouse type.
/// Account creation is intentionally not offered in the app (App Store rules
/// require Sign in with Apple alongside third-party sign-up); users sign up at
/// linksort.com.
struct AuthFlowView: View {
    @State private var screen: AuthScreen = .signIn
    @Environment(AppState.self) private var app

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 24)
                    Group {
                        switch screen {
                        case .signIn: SignInView(screen: $screen)
                        case .forgotPassword: ForgotPasswordView(screen: $screen)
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
        }
        .background(Color.white)
        .animation(.easeInOut(duration: 0.15), value: screen)
        .overlay(alignment: .top) {
            if let reason = app.signedOutReason {
                Text(reason)
                    .font(.lsSm)
                    .foregroundStyle(.white)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Theme.Colors.gray800)
            }
        }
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
                if screen != .signIn {
                    Button("Sign in") { screen = .signIn }
                        .buttonStyle(.ls(.ghost))
                }
            }
        }
        .frame(height: Theme.Layout.headerHeight)
    }

    private var footer: some View {
        MouseTypeView(alignment: .center)
            .frame(height: 128)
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
