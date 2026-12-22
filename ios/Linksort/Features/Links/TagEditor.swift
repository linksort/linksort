import SwiftUI
import LinksortKit

/// `TagEditor.jsx`: chips with ×, and an outline "+ Add tag" button that turns
/// into an inline field accepting only `[a-z0-9-]`; Return commits, Escape cancels.
struct TagEditor<Extra: View>: View {
    @Binding var tags: [String]
    var onCommit: (([String]) -> Void)? = nil
    /// Extra chips rendered in the same wrap after the add button (the link
    /// page puts its auto tags here so personal and auto tags share one line).
    @ViewBuilder var extra: () -> Extra

    init(tags: Binding<[String]>, onCommit: (([String]) -> Void)? = nil, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        _tags = tags
        self.onCommit = onCommit
        self.extra = extra
    }

    @State private var isEditing = false
    @State private var newTag = ""
    @State private var validationError: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    TagChip(text: tag) { remove(tag) }
                }
                if isEditing {
                    HStack(spacing: 4) {
                        TextField("Type your tag name", text: $newTag)
                            .font(.lsXs)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                            .submitLabel(.done)
                            .focused($focused)
                            .onSubmit(commit)
                            .onChange(of: newTag) { _, value in
                                let cleaned = TagValidation.sanitizeInput(value)
                                if cleaned != value { newTag = cleaned }
                            }
                            .onKeyPress(.escape) { cancel(); return .handled }
                            .padding(.horizontal, 8)
                            .frame(width: 150, height: 24)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                        Button(action: commit) {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add tag")
                        Button(action: cancel) {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel")
                    }
                    .foregroundStyle(Theme.Colors.gray800)
                    .padding(.horizontal, 4)
                    .frame(height: 32)
                    .background(Theme.Colors.gray100)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                } else {
                    Button {
                        isEditing = true
                        focused = true
                    } label: {
                        LSLabel(title: "Add tag", systemImage: "plus", iconSize: 10)
                    }
                    .buttonStyle(.ls(.outline, size: .sm))
                    .accessibilityIdentifier("add-tag")
                }
                extra()
            }
            if let validationError {
                Text(validationError).font(.lsXs).foregroundStyle(Theme.Colors.red800)
            }
        }
        .onChange(of: isEditing) { _, editing in
            if editing { DispatchQueue.main.async { focused = true } }
        }
    }

    private func commit() {
        let value = newTag
        guard !value.isEmpty else { cancel(); return }
        guard TagValidation.isValid(value) else {
            validationError = "Invalid tag."
            return
        }
        validationError = nil
        if !tags.contains(value) {
            tags.append(value)
            onCommit?(tags)
        }
        newTag = ""
        isEditing = false
    }

    private func cancel() {
        newTag = ""
        validationError = nil
        isEditing = false
    }

    private func remove(_ tag: String) {
        tags.removeAll { $0 == tag }
        onCommit?(tags)
    }
}

/// `InlineTagEditor.jsx`: saves immediately via PATCH `userTags`, with a
/// "Saving…" indicator. `extra` chips (the auto tags) share the wrap.
struct InlineTagEditor<Extra: View>: View {
    let link: Link
    @ViewBuilder var extra: () -> Extra
    @Environment(Store.self) private var store
    @State private var tags: [String]
    @State private var isSaving = false

    init(link: Link, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        self.link = link
        self.extra = extra
        _tags = State(initialValue: link.userTags)
    }

    var body: some View {
        TagEditor(tags: $tags, onCommit: { newTags in
            Task {
                isSaving = true
                do { try await store.saveUserTags(linkId: link.id, newTags) } catch {
                    store.toasts.error(error)
                    tags = store.link(id: link.id)?.userTags ?? link.userTags
                }
                isSaving = false
            }
        }) {
            if isSaving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Saving...").font(.lsXs).foregroundStyle(Theme.Colors.gray500)
                }
                .frame(height: 32)
            }
            extra()
        }
        .onChange(of: link.userTags) { _, newValue in
            if !isSaving { tags = newValue }
        }
    }
}
