import SwiftUI
import LinksortKit

@main
struct LinksortApp: App {
    @State private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Theme.registerFonts()
        let appState = AppState()
        // Before anything else: StoreKit reports at launch what happened to
        // purchases while the app wasn't running.
        appState.purchases.startListening()
        _appState = State(initialValue: appState)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appState)
                .environment(appState.store)
                .environment(appState.filters)
                .environment(appState.router)
                .environment(appState.toasts)
                .environment(appState.chat)
                .environment(appState.purchases)
                .preferredColorScheme(.light)
                .tint(Theme.Colors.brand500)
                .task { await appState.bootstrap() }
                .onOpenURL { url in
                    Task { _ = await appState.handleOAuthCallback(url: url) }
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        Task { await appState.refreshOnForeground() }
                    case .background:
                        // A new foreground session may trigger another link review.
                        appState.chat.resetLinkReviewAttempt()
                    default:
                        break
                    }
                }
        }
    }
}

/// Switches between the auth flow and the signed-in shell.
struct RootView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        ZStack {
            switch app.session {
            case .loading:
                LaunchLoadingView()
            case .signedOut:
                AuthFlowView()
                    .transition(.opacity)
            case .signedIn:
                AppShell()
                    .transition(.opacity)
            case let .offline(error):
                OfflineView(error: error)
            }
            ToastOverlay()
        }
        .animation(.easeInOut(duration: 0.2), value: app.session)
    }
}

struct LaunchLoadingView: View {
    var body: some View {
        VStack(spacing: 24) {
            LogoView(width: 144, height: 72)
            ProgressView().tint(Theme.Colors.brand500)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white)
    }
}

/// Connectivity error screen with retry.
struct OfflineView: View {
    @Environment(AppState.self) private var app
    let error: APIError
    @State private var retrying = false

    var body: some View {
        VStack(spacing: 16) {
            LogoView(width: 120, height: 60)
            ErrorIllustration()
            Text("Whoops! We couldn't reach Linksort.")
                .font(.lsHeadingMd)
                .foregroundStyle(Theme.Colors.gray800)
            Text(error.message)
                .font(.lsMonoSm)
                .foregroundStyle(Theme.Colors.gray600)
                .multilineTextAlignment(.center)
            Text("Check your connection and try again.")
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
            Button {
                retrying = true
                Task {
                    await app.bootstrap()
                    retrying = false
                }
            } label: {
                if retrying { ProgressView().tint(.white) } else { Text("Retry") }
            }
            .buttonStyle(.ls(.brand))
            .disabled(retrying)

            Button("Sign out") { app.signOut() }
                .buttonStyle(.ls(.ghost))
        }
        .padding(24)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white)
    }
}
