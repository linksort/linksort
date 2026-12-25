import SwiftUI
import AuthenticationServices
import LinksortKit

extension APIError {
    /// Web: `mutation.error?.message || mutation.error?.email`
    var emailFieldError: String? {
        guard formError == nil, case let .server(_, fields) = self else { return nil }
        return fields["message"] ?? fields["email"]
    }

    /// An error that isn't about what was typed: no connection, or a server
    /// that failed. It shows above the submit button, not under a field.
    var formError: String? {
        if case let .server(status, _) = self, status < 500 { return nil }
        return message
    }
}

// MARK: - Sign in (`SignIn.jsx`)

struct SignInView: View {
    @Binding var screen: AuthScreen
    /// A request is running, so nothing may leave this form or send another.
    @Binding var isBusy: Bool
    @Environment(AppState.self) private var app

    @State private var email = ""
    @State private var password = ""
    @State private var error: APIError?
    @State private var isWebSignInRunning = false

    private var emailFieldError: String? { error?.emailFieldError }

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
            FormError(text: error?.formError)
            SubmitButton(title: "Submit", isLoading: isBusy && !isWebSignInRunning, action: submit)
                .disabled(isBusy)
                .accessibilityIdentifier("signin-submit")
                .padding(.bottom, 16)
            Button("I forgot my password.") { screen = .forgotPassword }
                .buttonStyle(.ls(.ghost, fullWidth: true))
                .disabled(isBusy)
                .padding(.bottom, 8)
            Button("Don't have an account? Sign up.") { screen = .signUp }
                .buttonStyle(.ls(.ghost, size: .sm, fullWidth: true))
                .disabled(isBusy)
                .multilineTextAlignment(.center)
                .padding(.bottom, 8)
            Button {
                startWebSignIn()
            } label: {
                if isWebSignInRunning { ProgressView() } else { Text("Sign in with linksort.com").foregroundStyle(Theme.Colors.gray600) }
            }
            .buttonStyle(.ls(.ghost, size: .sm, fullWidth: true))
            .disabled(isBusy)
        }
    }

    private func submit() {
        guard !isBusy else { return }
        guard !email.isEmpty, !password.isEmpty else {
            error = .server(status: 400, fields: ["message": "Please enter your email and password."])
            return
        }
        isBusy = true
        error = nil
        Task {
            do {
                try await app.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password)
            } catch let e as APIError {
                error = e
            } catch {
                self.error = .unknown(error.localizedDescription)
            }
            isBusy = false
        }
    }

    /// Fallback OAuth-ish flow via `ASWebAuthenticationSession`.
    private func startWebSignIn() {
        isBusy = true
        isWebSignInRunning = true
        error = nil
        let session = ASWebAuthenticationSession(url: LinksortConfig.oauthURL, callbackURLScheme: LinksortConfig.urlScheme) { url, err in
            Task { @MainActor in
                // Stay busy until the app has learned whose token came back.
                defer { webSignInEnded() }
                if let url {
                    _ = await app.handleOAuthCallback(url: url)
                } else if let err, (err as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                    error = .unknown(err.localizedDescription)
                }
            }
        }
        session.presentationContextProvider = WebAuthPresentationContext.shared
        session.prefersEphemeralWebBrowserSession = false
        if !session.start() { webSignInEnded() }
    }

    private func webSignInEnded() {
        isWebSignInRunning = false
        isBusy = false
    }
}

final class WebAuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WebAuthPresentationContext()
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

// MARK: - Sign up (`SignUp.jsx`)

/// The server checks the form, so its messages show under the fields.
struct SignUpView: View {
    @Binding var screen: AuthScreen
    /// A request is running, so nothing may leave this form or send another.
    @Binding var isBusy: Bool
    @Environment(AppState.self) private var app

    @State private var firstName = ""
    @State private var lastName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var error: APIError?

    @FocusState private var isLastNameFocused: Bool
    @FocusState private var isEmailFocused: Bool
    @FocusState private var isPasswordFocused: Bool

    var body: some View {
        FloatingPill {
            AuthHeading(text: "Sign up")
            fields
                // Also puts the keyboard away, which could cover an error.
                .disabled(isBusy)
            Text(.init("By signing up, you agree to the [Terms of service](\(LinksortConfig.termsURL.absoluteString)) and [Privacy policy](\(LinksortConfig.privacyURL.absoluteString))."))
                .font(.lsSm)
                .foregroundStyle(Theme.Colors.gray600)
                .tint(Theme.Colors.brand500)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("signup-terms")
                .padding(.bottom, 24)
            FormError(text: error?.formError)
            SubmitButton(title: "Submit", isLoading: isBusy, action: submit)
                .accessibilityIdentifier("signup-submit")
                .padding(.bottom, 16)
            Button("Already have an account? Sign in.") { screen = .signIn }
                .buttonStyle(.ls(.ghost, size: .sm, fullWidth: true))
                .disabled(isBusy)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder private var fields: some View {
        FormField(label: "First name", isRequired: true, error: error?.field("firstName")) {
            LSTextField(placeholder: "", text: $firstName, isInvalid: error?.field("firstName") != nil, contentType: .givenName, autocapitalization: .words, submitLabel: .next, onSubmit: { isLastNameFocused = true })
                .accessibilityIdentifier("signup-first-name")
        }
        .padding(.bottom, 24)
        FormField(label: "Last name", error: error?.field("lastName")) {
            LSTextField(placeholder: "", text: $lastName, isInvalid: error?.field("lastName") != nil, contentType: .familyName, autocapitalization: .words, submitLabel: .next, onSubmit: { isEmailFocused = true }, focus: $isLastNameFocused)
                .accessibilityIdentifier("signup-last-name")
        }
        .padding(.bottom, 24)
        FormField(label: "Email address", isRequired: true, error: error?.emailFieldError, helper: "We'll never sell your email.") {
            LSTextField(placeholder: "", text: $email, isInvalid: error?.emailFieldError != nil, keyboard: .emailAddress, contentType: .username, autocapitalization: .never, submitLabel: .next, onSubmit: { isPasswordFocused = true }, focus: $isEmailFocused)
                .accessibilityIdentifier("signup-email")
        }
        .padding(.bottom, 24)
        FormField(label: "Password", isRequired: true, error: error?.field("password"), helper: "Your password must be at least six characters long.") {
            // Not `.newPassword`: without iCloud Keychain, iOS tries to suggest
            // a strong password, fails, and drops what is typed.
            LSTextField(placeholder: "", text: $password, isSecure: true, isInvalid: error?.field("password") != nil, contentType: .password, autocapitalization: .never, submitLabel: .go, onSubmit: submit, focus: $isPasswordFocused)
                .accessibilityIdentifier("signup-password")
        }
        .padding(.bottom, 24)
    }

    private func submit() {
        guard !isBusy else { return }
        isBusy = true
        error = nil
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespaces) }
        Task {
            do {
                try await app.signUp(SignUpRequest(email: trimmed(email), firstName: trimmed(firstName), lastName: trimmed(lastName), password: password))
            } catch let e as APIError {
                error = e
            } catch {
                self.error = .unknown(error.localizedDescription)
            }
            isBusy = false
        }
    }
}

// MARK: - Forgot password (`ForgotPassword.jsx`)

struct ForgotPasswordView: View {
    @Binding var screen: AuthScreen
    /// A request is running, so nothing may leave this form or send another.
    @Binding var isBusy: Bool
    @Environment(AppState.self) private var app

    @State private var email = ""
    @State private var error: APIError?

    var body: some View {
        FloatingPill {
            AuthHeading(text: "Forgot password")
            FormField(label: "Email address", error: error?.emailFieldError, helper: "We'll send an email with a link that allows you to reset your password, if your address is in our records.") {
                LSTextField(placeholder: "", text: $email, isInvalid: error?.emailFieldError != nil, keyboard: .emailAddress, contentType: .username, autocapitalization: .never, submitLabel: .go, onSubmit: submit)
            }
            .padding(.bottom, 24)
            FormError(text: error?.formError)
            SubmitButton(title: "Submit", isLoading: isBusy, action: submit)
                .padding(.bottom, 16)
            Button("Go back to sign in") { screen = .signIn }
                .buttonStyle(.ls(.ghost, fullWidth: true))
                .disabled(isBusy)
        }
    }

    private func submit() {
        guard !isBusy, !email.isEmpty else { return }
        isBusy = true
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
            isBusy = false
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
