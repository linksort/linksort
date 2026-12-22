import SwiftUI
import LinksortKit

/// `NotebookPanel.jsx`: everything the user wrote about one link — "Your note"
/// on top, then one card per highlight in document order. Rendered either as
/// a column beside the article or inside a bottom sheet; the parent owns all
/// state so switching between the two never loses a draft.
struct NotebookPanel: View {
    @Binding var annotation: String
    let isSavingAnnotation: Bool
    let highlights: [Highlight]
    let orphanedIds: Set<String>
    let activeHighlightId: String?
    let editingHighlightId: String?
    let hasArticle: Bool
    let onJump: (String) -> Void
    let onStartEdit: (String) -> Void
    let onSaveNote: (String, String) -> Void
    let onRemove: (String) -> Void
    /// Present only in the sheet (shows the close button).
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Notebook")
                    .font(.lsSmSemibold)
                    .foregroundStyle(Theme.Colors.gray800)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let onClose {
                    LSIconButton(systemImage: "xmark", label: "Close notebook", variant: .ghost, size: .sm, action: onClose)
                        .accessibilityIdentifier("notebook-close")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: Theme.Layout.toolbarHeight)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            sectionLabel("Your note")
                            Spacer()
                            Text(isSavingAnnotation ? "Saving…" : (annotation.isEmpty ? "" : "Saved"))
                                .font(.lsXs)
                                .foregroundStyle(Theme.Colors.gray600)
                                .frame(minWidth: 48, alignment: .trailing)
                                .accessibilityIdentifier("note-save-state")
                        }
                        AutoGrowTextEditor(text: $annotation, placeholder: "Why did you save this?", minHeight: 72, maxHeight: 384)
                            .accessibilityLabel("Your note about this link")
                            .accessibilityIdentifier("notes-editor")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel(highlights.isEmpty ? "Highlights" : "Highlights · \(highlights.count)")
                        if highlights.isEmpty {
                            Text(hasArticle ? "Select some text in the article to highlight it." : "There's no article text to highlight for this link.")
                                .font(.lsSm)
                                .foregroundStyle(Theme.Colors.gray600)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(highlights) { h in
                                    HighlightCardView(
                                        highlight: h,
                                        isOrphaned: orphanedIds.contains(h.id),
                                        isActive: activeHighlightId == h.id,
                                        isEditing: editingHighlightId == h.id,
                                        onJump: { onJump(h.id) },
                                        onStartEdit: { onStartEdit(h.id) },
                                        onSaveNote: { onSaveNote(h.id, $0) },
                                        onRemove: { onRemove(h.id) }
                                    )
                                    .id("highlight-card-\(h.id)")
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notebook-panel")
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.lsLabel)
            .kerning(0.6)
            .foregroundStyle(Theme.Colors.gray600)
            .accessibilityAddTraits(.isHeader)
    }
}

/// `HighlightCard.jsx`: one highlight in the Notebook — the quoted text behind
/// a yellow edge, its optional note (editable in place with debounced
/// auto-save), and a ⋯ menu.
struct HighlightCardView: View {
    let highlight: Highlight
    var isOrphaned = false
    var isActive = false
    var isEditing = false
    let onJump: () -> Void
    let onStartEdit: () -> Void
    let onSaveNote: (String) -> Void
    let onRemove: () -> Void

    @Environment(Store.self) private var store
    @State private var expanded = false
    @State private var draft = ""
    @State private var dirty = false
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var noteFocused: Bool

    private static let clampThreshold = 200
    private var isLong: Bool { highlight.exact.count > Self.clampThreshold }
    private var showsNoteField: Bool { isEditing || highlight.hasNote }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 4) {
                Button(action: onJump) {
                    Text(highlight.exact)
                        .font(.lsSm)
                        .lineSpacing(3)
                        .foregroundStyle(Theme.Colors.gray800)
                        .lineLimit(expanded || !isLong ? nil : 3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isOrphaned)
                .accessibilityLabel("Show highlight in article: \(highlight.exact)")
                .accessibilityIdentifier("highlight-card-quote")

                Menu {
                    Button(action: onStartEdit) {
                        Label(highlight.hasNote ? "Edit note" : "Add note", systemImage: "square.and.pencil")
                    }
                    Button {
                        UIPasteboard.general.string = highlight.exact
                        store.toasts.success("Copied highlight")
                    } label: {
                        Label("Copy text", systemImage: "doc.on.doc")
                    }
                    Button(role: .destructive, action: onRemove) {
                        Label("Remove highlight", systemImage: "trash")
                    }
                } label: {
                    CustomIconView(d: CustomIcon.dotsVertical, size: 12)
                        .foregroundStyle(Theme.Colors.gray800)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Highlight actions")
                .accessibilityIdentifier("highlight-card-menu")
            }

            if isLong {
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                    .font(.lsXs)
                    .foregroundStyle(Theme.Colors.gray600)
                    .buttonStyle(.plain)
            }

            if isOrphaned {
                Text("Text no longer found in the article.")
                    .font(.lsXs)
                    .foregroundStyle(Theme.Colors.gray600)
            }

            if showsNoteField {
                AutoGrowTextEditor(text: $draft, placeholder: "Add a note…", minHeight: 28, maxHeight: 240, bordered: false, font: .lsSm, color: Theme.Colors.gray700, focused: $noteFocused)
                    .padding(.trailing, 24)
                    .accessibilityLabel("Note on this highlight")
                    .accessibilityIdentifier("highlight-card-note")
                    .onChange(of: draft) { _, value in
                        guard dirty || value != highlight.note else { return }
                        dirty = true
                        saveTask?.cancel()
                        saveTask = Task {
                            try? await Task.sleep(for: .seconds(1))
                            guard !Task.isCancelled else { return }
                            flush()
                        }
                    }
                    .onChange(of: noteFocused) { _, focused in
                        if !focused { saveTask?.cancel(); flush() }
                    }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(isActive ? Theme.Colors.gray300 : Theme.Colors.gray100, lineWidth: 1))
        .overlay(alignment: .leading) {
            // The 3px highlighter edge, inset so it follows the card's corners.
            RoundedRectangle(cornerRadius: 1.5).fill(Theme.Colors.highlight200).frame(width: 3).padding(.vertical, 4)
        }
        .onAppear { draft = highlight.note }
        .onChange(of: highlight.note) { _, value in
            if !dirty { draft = value }
        }
        .onChange(of: isEditing) { _, editing in
            if editing { DispatchQueue.main.async { noteFocused = true } }
        }
        .onAppear { if isEditing { DispatchQueue.main.async { noteFocused = true } } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("highlight-card")
    }

    private func flush() {
        guard dirty, draft != highlight.note else { dirty = false; return }
        dirty = false
        onSaveNote(draft)
    }
}

/// `AutoGrowTextarea.jsx`: a text editor that grows with its content (and
/// shrinks back), capped by `maxHeight`.
struct AutoGrowTextEditor: View {
    @Binding var text: String
    let placeholder: String
    var minHeight: CGFloat = 72
    var maxHeight: CGFloat = 320
    var bordered = true
    var font: Font = .lsSm
    var color: Color = Theme.Colors.gray800
    var focused: FocusState<Bool>.Binding? = nil

    @FocusState private var ownFocus: Bool

    private var isFocused: Bool { focused?.wrappedValue ?? ownFocus }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(font)
                    .foregroundStyle(Theme.Colors.gray500)
                    .padding(.horizontal, bordered ? 12 : 8)
                    .padding(.vertical, bordered ? 8 : 4)
                    .allowsHitTesting(false)
            }
            Group {
                if let focused {
                    TextEditor(text: $text).focused(focused)
                } else {
                    TextEditor(text: $text).focused($ownFocus)
                }
            }
            .font(font)
            .lineSpacing(3)
            .foregroundStyle(color)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, bordered ? 7 : 3)
            .padding(.vertical, bordered ? 0 : -4)
            .frame(minHeight: minHeight, maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
        }
        .background(Color.white)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(bordered ? (isFocused ? Theme.Colors.accent : Theme.Colors.gray200) : .clear, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            if let focused { focused.wrappedValue = true } else { ownFocus = true }
        }
    }
}
