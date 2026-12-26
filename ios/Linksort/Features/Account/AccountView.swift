import SwiftUI
import UniformTypeIdentifiers
import LinksortKit

/// `Account.jsx`: Profile · Plan · AI features · API Access · Import from Pocket · Download Your Data · Danger.
struct AccountView: View {
    @Environment(AppState.self) private var app
    @Environment(Store.self) private var store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                ProfileSection()
                LSDivider()
                if let plan = store.user.flatMap(PlanSummary.init) {
                    PlanSection(plan: plan)
                    LSDivider()
                }
                if let user = store.user, user.needsAIConsent || user.aiConsent != nil {
                    AIFeaturesSection(consent: user.aiConsent)
                    LSDivider()
                }
                APIAccessSection()
                LSDivider()
                ImportPocketSection()
                LSDivider()
                DownloadDataSection()
                LSDivider()
                DangerSection()
            }
            .padding(24)
            .padding(.bottom, 16)
            .frame(maxWidth: Theme.Layout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.white)
        // The plan, the profile or the AI choice may have changed elsewhere.
        .task { _ = try? await store.refreshUser() }
        .accessibilityIdentifier("account")
    }
}

private struct SectionHeading: View {
    let text: String
    var body: some View {
        Text(text).font(.lsHeadingMd).foregroundStyle(Theme.Colors.gray800).accessibilityAddTraits(.isHeader)
    }
}

struct ProfileFields: Equatable {
    var firstName = ""
    var lastName = ""
    var email = ""

    init() {}
    init(_ user: User) {
        firstName = user.firstName
        lastName = user.lastName
        email = user.email
    }

    /// Takes over what is `new`, except in fields that were edited since `old`.
    mutating func update(from old: ProfileFields, to new: ProfileFields) {
        for field in [\ProfileFields.firstName, \.lastName, \.email] where self[keyPath: field] == old[keyPath: field] {
            self[keyPath: field] = new[keyPath: field]
        }
    }

    var trimmed: ProfileFields {
        var fields = self
        for field in [\ProfileFields.firstName, \.lastName, \.email] {
            fields[keyPath: field] = self[keyPath: field].trimmingCharacters(in: .whitespaces)
        }
        return fields
    }
}

private struct ProfileSection: View {
    @Environment(Store.self) private var store
    @State private var fields = ProfileFields()
    /// What the account had when `fields` was last updated.
    @State private var saved = ProfileFields()
    @State private var isSubmitting = false
    @State private var error: APIError?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(text: "Profile")
            FormField(label: "First name", error: error?.field("firstName")) {
                LSTextField(placeholder: "", text: $fields.firstName, isInvalid: error?.field("firstName") != nil, contentType: .givenName, autocapitalization: .words)
            }
            FormField(label: "Last name", error: error?.field("lastName")) {
                LSTextField(placeholder: "", text: $fields.lastName, isInvalid: error?.field("lastName") != nil, contentType: .familyName, autocapitalization: .words)
            }
            FormField(label: "Email address", error: error.flatMap { e in e.field("email") ?? (e.fieldErrors.isEmpty ? e.message : nil) }, helper: "We'll never sell your email.") {
                LSTextField(placeholder: "", text: $fields.email, isInvalid: error?.field("email") != nil, keyboard: .emailAddress, contentType: .emailAddress, autocapitalization: .never)
            }
            Button {
                submit()
            } label: {
                if isSubmitting { ProgressView().tint(.white) } else { Text("Update") }
            }
            .buttonStyle(.ls(.brand))
            .disabled(isSubmitting)
        }
        .frame(maxWidth: 400, alignment: .leading)
        .onChange(of: store.user.map(ProfileFields.init), initial: true) { _, new in
            guard let new else { return }
            fields.update(from: saved, to: new)
            saved = new
        }
    }

    private func submit() {
        isSubmitting = true
        error = nil
        let sent = fields
        Task {
            do {
                let request = sent.trimmed
                try await store.updateUser(UpdateUserRequest(email: request.email, firstName: request.firstName, lastName: request.lastName))
                // Saved, so no longer edited, unless somebody typed meanwhile.
                if let user = store.user { fields.update(from: sent, to: ProfileFields(user)) }
            } catch APIError.cancelled {
            } catch let e as APIError {
                error = e
                store.toasts.error("Whoops. That didn't work.")
            } catch {
                self.error = .unknown(error.localizedDescription)
                store.toasts.error("Whoops. That didn't work.")
            }
            isSubmitting = false
        }
    }
}

/// The answer about AI. Turning AI on goes through `AIConsentView`, so what is
/// sent is always said first.
private struct AIFeaturesSection: View {
    let consent: AIConsent?
    @Environment(Store.self) private var store
    @State private var isAIConsentOpen = false
    @State private var isSubmitting = false

    private var status: String {
        switch consent?.allowed {
        case true?: return "AI is on for this account."
        case false?: return "AI is off for this account."
        case nil: return "AI is off in this app until you choose."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(text: "AI Features")
            Text(status)
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
                .accessibilityIdentifier("ai-status")
            if consent?.allowed == true {
                Button { turnOff() } label: {
                    if isSubmitting { ProgressView() } else { Text("Turn off AI") }
                }
                .buttonStyle(.ls(.solid))
                .disabled(isSubmitting)
                .accessibilityIdentifier("ai-turn-off")
            } else {
                Button(consent == nil ? "Review and choose" : "Turn on AI") { isAIConsentOpen = true }
                    .buttonStyle(.ls(.solid))
                    .accessibilityIdentifier("ai-consent-review")
            }
        }
        .frame(maxWidth: 400, alignment: .leading)
        .aiConsentSheet(isPresented: $isAIConsentOpen)
    }

    private func turnOff() {
        isSubmitting = true
        Task {
            do { try await store.setAIConsent(allowed: false) } catch { store.toasts.error(error) }
            isSubmitting = false
        }
    }
}

private struct APIAccessSection: View {
    @Environment(Store.self) private var store
    @State private var isShowing = false

    private var token: String { store.user?.token ?? "" }
    private var masked: String {
        guard token.count > 4 else { return token }
        return String(repeating: "*", count: token.count - 4) + token.suffix(4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(text: "API Access")
            Text("Use this API key to access Linksort programatically.").font(.lsBody).foregroundStyle(Theme.Colors.gray800)
            Text(isShowing ? token : masked)
                .font(.lsMonoSm)
                .foregroundStyle(Theme.Colors.gray800)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 12)
                .frame(height: Theme.Layout.buttonHeight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.Colors.gray200, lineWidth: 1))
                .textSelection(.enabled)
                .accessibilityLabel(isShowing ? "API key \(token)" : "API key hidden")
            FlowLayout(spacing: 8, lineSpacing: 8) {
                Button(isShowing ? "Hide Key" : "Show Key") { isShowing.toggle() }
                    .buttonStyle(.ls(.solid))
                Button {
                    UIPasteboard.general.string = token
                    store.toasts.success("Copied API key to clipboard")
                } label: { LSLabel(title: "Copy", systemImage: "doc.on.doc") }
                    .buttonStyle(.ls(.solid))
                SwiftUI.Link(destination: LinksortConfig.docsURL) {
                    LSLabel(title: "API Docs", systemImage: "arrow.right", trailing: true)
                }
                .buttonStyle(.ls(.solid))
            }
        }
        .frame(maxWidth: 400, alignment: .leading)
    }
}

private struct ImportPocketSection: View {
    @Environment(Store.self) private var store
    @State private var isPicking = false
    @State private var isUploading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(text: "Import from Pocket")
            Text("Upload the CSV you exported from Pocket to import your links to Linksort.").font(.lsBody).foregroundStyle(Theme.Colors.gray800)
            Button {
                isPicking = true
            } label: {
                if isUploading { ProgressView() } else { Text("Upload CSV") }
            }
            .buttonStyle(.ls(.solid))
            .disabled(isUploading)
        }
        .frame(maxWidth: 400, alignment: .leading)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.commaSeparatedText, .plainText, .data], allowsMultipleSelection: false) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            upload(url)
        }
    }

    private func upload(_ url: URL) {
        isUploading = true
        Task {
            defer { isUploading = false }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let imported = try await store.api.importPocket(csv: data, filename: url.lastPathComponent)
                store.toasts.show("Import complete", description: imported == 1 ? "1 link imported." : "\(imported) links imported.")
                store.invalidateAllLinks()
                _ = try? await store.refreshUser()
            } catch {
                store.toasts.error("Import failed", because: error)
            }
        }
    }
}

private struct DownloadDataSection: View {
    @Environment(Store.self) private var store
    @State private var isDownloading = false
    @State private var fileURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(text: "Download Your Data")
            Text("This will download a ZIP file containing all of your data in JSON format.").font(.lsBody).foregroundStyle(Theme.Colors.gray800)
            Button {
                download()
            } label: {
                if isDownloading { ProgressView() } else { Text("Download Data") }
            }
            .buttonStyle(.ls(.solid))
            .disabled(isDownloading)
        }
        .frame(maxWidth: 400, alignment: .leading)
        .sheet(isPresented: Binding(get: { fileURL != nil }, set: { if !$0 { fileURL = nil } })) {
            if let fileURL {
                ShareSheet(items: [fileURL])
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private func download() {
        isDownloading = true
        Task {
            defer { isDownloading = false }
            do {
                let data = try await store.api.downloadUserData()
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("linksort-data.zip")
                try data.write(to: url, options: .atomic)
                fileURL = url
            } catch {
                store.toasts.error(error)
            }
        }
    }
}

private struct DangerSection: View {
    @Environment(AppState.self) private var app
    @Environment(Store.self) private var store
    @Environment(PlusPurchases.self) private var purchases
    @State private var confirming = false
    /// Apple goes on billing after the account is gone, and only the
    /// subscriber can stop it.
    @State private var isWarning = false
    @State private var warning = PlusPurchases.DeletionWarning.billing
    @State private var isManaging = false
    @State private var isDeleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(text: "Danger")
            Text("This will instantly delete your account and all of your data. Please be careful.").font(.lsBody).foregroundStyle(Theme.Colors.gray800)
            Button {
                confirm()
            } label: {
                if isDeleting { ProgressView().tint(.white) } else { Text("Delete account") }
            }
            .buttonStyle(.ls(.red))
            .disabled(isDeleting)
        }
        .frame(maxWidth: 400, alignment: .leading)
        .alert("Are you sure you want to delete your account?", isPresented: $confirming) {
            Button("Yes, Delete", role: .destructive) {
                delete()
            }
            Button("No, Cancel", role: .cancel) {}
        } message: {
            Text("This action cannot be reversed and it will not be possible to recover your data.")
        }
        .alert(warning == .billing ? "Apple will keep billing you" : "Apple may still bill you", isPresented: $isWarning) {
            if warning == .billing { Button("Manage subscription") { isManaging = true } }
            Button("Delete anyway", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(warning == .billing
                ? "Deleting your account doesn't cancel your App Store subscription. Cancel it first if you don't want to be charged again. Deleting can't be reversed, and your data can't be recovered."
                : "You asked to buy Linksort Plus. Deleting your account doesn't withdraw the request. If it's approved later, Apple will charge for it. Deleting can't be reversed, and your data can't be recovered.")
        }
        .refreshingManageSubscriptions(isPresented: $isManaging)
    }

    /// The subscription may have changed elsewhere, so ask before choosing the
    /// question.
    private func confirm() {
        isDeleting = true
        Task {
            _ = try? await store.refreshUser()
            isDeleting = false
            guard app.isSignedIn else { return }
            if let warning = purchases.deletionWarning {
                self.warning = warning
                isWarning = true
            } else {
                confirming = true
            }
        }
    }

    private func delete() {
        isDeleting = true
        Task {
            do { try await app.deleteAccount() } catch { store.toasts.error(error) }
            isDeleting = false
        }
    }
}

/// UIActivityViewController wrapper (share sheet / save to Files).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
