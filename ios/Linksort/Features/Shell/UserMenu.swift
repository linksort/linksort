import SwiftUI
import LinksortKit

/// `TopRightUserMenu.jsx`: settings gear menu (`sm` gray chip) with view
/// picker, Blog, Browser extension, Manage account, Sign out.
struct UserMenu: View {
    let joined: Bool
    @Environment(AppState.self) private var app
    @Environment(Router.self) private var router
    @Environment(FilterState.self) private var filters

    var body: some View {
        Menu {
            Section("View") {
                Picker("View", selection: Binding(get: { filters.view }, set: { filters.setView($0) })) {
                    Label("Condensed view", systemImage: "list.bullet").tag(ViewSetting.condensed)
                    Label("Comfy view", systemImage: "line.3.horizontal").tag(ViewSetting.tall)
                    Label("Tiled view", systemImage: "square.grid.2x2").tag(ViewSetting.tiles)
                }
                .pickerStyle(.inline)
            }
            Section {
                SwiftUI.Link(destination: LinksortConfig.blogURL) { Label("Blog", systemImage: "arrow.up.right.square") }
                SwiftUI.Link(destination: LinksortConfig.feedbackURL) { Label("Give Feedback", systemImage: "bubble.left.and.text.bubble.right") }
                Button { router.push(.extensions) } label: { Label("Browser extension", systemImage: "puzzlepiece.extension") }
            }
            Section {
                Button { router.push(.account) } label: { Label("Manage account", systemImage: "person.crop.circle") }
                Button(role: .destructive) { app.signOut() } label: { Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right") }
            }
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.Colors.gray800)
                .frame(width: Theme.Layout.buttonHeightSm, height: Theme.Layout.buttonHeightSm)
                .background(Theme.Colors.gray100)
                .clipShape(joined ? AnyShape(UnevenRoundedRectangle(bottomTrailingRadius: Theme.Radius.lg, topTrailingRadius: Theme.Radius.lg)) : AnyShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)))
        }
        .accessibilityLabel("Options")
        .accessibilityIdentifier("user-menu")
    }
}

/// `TopRightViewPicker.jsx`: segmented icon buttons (condensed / comfy / tiled).
struct ViewPicker: View {
    @Environment(FilterState.self) private var filters

    var body: some View {
        HStack(spacing: 0) {
            segment(.condensed, custom: CustomIcon.condensedList, label: "Condensed view", leading: true)
            Rectangle().fill(Theme.Colors.gray200).frame(width: 1, height: Theme.Layout.buttonHeight)
            segment(.tall, custom: CustomIcon.menu, label: "Comfy view", leading: false)
            Rectangle().fill(Theme.Colors.gray200).frame(width: 1, height: Theme.Layout.buttonHeight)
            segment(.tiles, custom: CustomIcon.tiles, label: "Tiled view", leading: false)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func segment(_ setting: ViewSetting, custom: String, label: String, leading: Bool) -> some View {
        let selected = filters.view == setting
        return Button { filters.setView(setting) } label: {
            CustomIconView(d: custom, size: 16)
                .foregroundStyle(selected ? .white : Theme.Colors.gray800)
                .frame(width: Theme.Layout.buttonHeight, height: Theme.Layout.buttonHeight)
                .background(selected ? Theme.Colors.brand500 : Theme.Colors.gray100)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// `TopRightNewLinkPopover.jsx`: "Add a new link" form.
struct NewLinkSheet: View {
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var url = ""
    @State private var isSubmitting = false
    @State private var error: APIError?
    @FocusState private var focused: Bool

    private var fieldError: String? {
        guard let error else { return nil }
        if case let .server(_, fields) = error { return fields["message"] ?? fields["url"] ?? error.message }
        return error.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Add a new link")
                    .font(.inter(Theme.Fonts.xl, weight: .semibold, relativeTo: .title3))
                    .foregroundStyle(Theme.Colors.gray800)
                Spacer()
                LSIconButton(systemImage: "xmark", label: "Close", variant: .ghost, size: .sm) { dismiss() }
            }
            .padding(.bottom, 16)
            FormField(label: "URL", error: fieldError) {
                LSTextField(placeholder: "https://zombo.com", text: $url, isInvalid: fieldError != nil, mono: true, keyboard: .URL, contentType: .URL, autocapitalization: .never, submitLabel: .go, onSubmit: submit)
                    .accessibilityIdentifier("new-link-url")
            }
            .padding(.bottom, 24)
            SubmitButton(title: "Submit", isLoading: isSubmitting, action: submit)
                .accessibilityIdentifier("new-link-submit")
            Spacer(minLength: 0)
        }
        .padding(24)
        .background(Color.white)
    }

    private func submit() {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSubmitting else { return }
        guard !trimmed.isEmpty else { error = .server(status: 400, fields: ["url": "This field is required."]); return }
        guard URLExtraction.isValidLinkInput(trimmed) else { error = .server(status: 400, fields: ["url": "This is not valid."]); return }
        isSubmitting = true
        error = nil
        Task {
            do {
                _ = try await store.createLink(CreateLinkRequest(url: trimmed))
                dismiss()
            } catch let e as APIError {
                error = e
            } catch {
                self.error = .unknown(error.localizedDescription)
            }
            isSubmitting = false
        }
    }
}
