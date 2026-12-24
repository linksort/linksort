import SwiftUI
import AuthenticationServices
import LinksortKit

// MARK: - Sign in (`SignIn.jsx`)

struct SignInView: View {
    @Binding var screen: AuthScreen
    @Environment(AppState.self) private var app

    @State private var email = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var error: APIError?
    @State private var isWebSignInRunning = false

    /// Web: `mutation.error?.message || mutation.error?.email`
    private var emailFieldError: String? {
        guard let error else { return nil }
        if case let .server(_, fields) = error { return fields["message"] ?? fields["email"] }
        return error.message
    }

    var body: some View {
        FloatingPill {
            AuthHeading(text: "Sign in")
            FormField(label: "Email address", error: emailFieldError) {
                LSTextField(placeholder: "", text: $email, isInvalid: emailFieldError != nil, keyboard: .emailAddress, contentType: .username, autocapitalization: .never, submitLabel: .next)
                    .accessibilityIdentifier("signin-email")
            }
            .padding(.bottom, 24)
            FormField(label: "Password", error: error?.field("password")) {
                LSTextField(placeholder: "", text: $password, isSecure: true, isInvalid: error?.field("password") != nil, contentType: .password, autocapitalization: .never, submitLabel: .go, onSubmit: submit)
                    .accessibilityIdentifier("signin-password")
            }
            .padding(.bottom, 32)
            SubmitButton(title: "Submit", isLoading: isSubmitting, action: submit)
                .accessibilityIdentifier("signin-submit")
                .padding(.bottom, 16)
            Button("I forgot my password.") { screen = .forgotPassword }
                .buttonStyle(.ls(.ghost, fullWidth: true))
                .padding(.bottom, 8)
            Button {
                startWebSignIn()
            } label: {
                if isWebSignInRunning { ProgressView() } else { Text("Sign in with linksort.com").foregroundStyle(Theme.Colors.gray600) }
            }
            .buttonStyle(.ls(.ghost, size: .sm, fullWidth: true))
            .disabled(isWebSignInRunning)
        }
    }

    private func submit() {
        guard !isSubmitting else { return }
        guard !email.isEmpty, !password.isEmpty else {
            error = .server(status: 400, fields: ["message": "Please enter your email and password."])
            return
        }
        isSubmitting = true
        error = nil
        Task {
            do {
                try await app.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password)
            } catch let e as APIError {
                error = e
            } catch {
                self.error = .unknown(error.localizedDescription)
            }
            isSubmitting = false
        }
    }

    /// Fallback OAuth-ish flow via `ASWebAuthenticationSession`.
    private func startWebSignIn() {
        isWebSignInRunning = true
        let session = ASWebAuthenticationSession(url: LinksortConfig.oauthURL, callbackURLScheme: LinksortConfig.urlScheme) { url, err in
            Task { @MainActor in
                // Stay busy until the app has learned whose token came back.
                defer { isWebSignInRunning = false }
                if let url {
                    _ = await app.handleOAuthCallback(url: url)
                } else if let err, (err as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                    error = .unknown(err.localizedDescription)
                }
            }
        }
        session.presentationContextProvider = WebAuthPresentationContext.shared
        session.prefersEphemeralWebBrowserSession = false
        if !session.start() { isWebSignInRunning = false }
    }
}

final class WebAuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebAuthPresentationContext()
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

// MARK: - Forgot password (`ForgotPassword.jsx`)

struct ForgotPasswordView: View {
    @Binding var screen: AuthScreen
    @Environment(AppState.self) private var app

    @State private var email = ""
    @State private var isSubmitting = false
    @State private var error: APIError?

    var body: some View {
        FloatingPill {
            AuthHeading(text: "Forgot password")
            FormField(label: "Email address", error: error.map { $0.field("email") ?? $0.message }, helper: "We'll send an email with a link that allows you to reset your password, if your address is in our records.") {
                LSTextField(placeholder: "", text: $email, isInvalid: error != nil, keyboard: .emailAddress, contentType: .username, autocapitalization: .never, submitLabel: .go, onSubmit: submit)
            }
            .padding(.bottom, 24)
            SubmitButton(title: "Submit", isLoading: isSubmitting, action: submit)
                .padding(.bottom, 16)
            Button("Go back to sign in") { screen = .signIn }
                .buttonStyle(.ls(.ghost, fullWidth: true))
        }
    }

    private func submit() {
        guard !isSubmitting, !email.isEmpty else { return }
        isSubmitting = true
        error = nil
        Task {
            do {
                try await app.forgotPassword(email: email.trimmingCharacters(in: .whitespaces))
                screen = .forgotPasswordSent
            } catch let e as APIError {
                error = e
            } catch {
                self.error = .unknown(error.localizedDescription)
            }
            isSubmitting = false
        }
    }
}

// MARK: - Sent email (`ForgotPasswordSentEmail.jsx`)

struct ForgotPasswordSentView: View {
    @Binding var screen: AuthScreen

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AuthHeading(text: "Check your email")
            Text("We just sent an email with a link that allows you to reset your password.")
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
            Button("Go back to sign in") { screen = .signIn }
                .buttonStyle(.ls(.ghost))
                .padding(.top, 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
