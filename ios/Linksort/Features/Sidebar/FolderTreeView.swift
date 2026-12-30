import SwiftUI
import UniformTypeIdentifiers
import LinksortKit

extension UTType {
    static let linksortDragItem = UTType(exportedAs: "com.linksort.drag-item")
}

/// Payload for drag & drop of links onto folders and folders onto folders.
struct DragPayload: Codable, Transferable, Hashable {
    enum Kind: String, Codable { case link, folder }
    var kind: Kind
    var id: String
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .linksortDragItem)
    }
}

/// `SidebarFolderTree.jsx`: "All", top-level folders (selected folder reveals its
/// children, exposes a ⋮ menu with Rename / Delete) and "+ New folder".
struct FolderTreeView: View {
    let onNewFolder: () -> Void
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(FilterState.self) private var filters
    @State private var isDropTargetRoot = false

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarButton.rowGap) {
            SidebarButton(title: "All", systemImage: "line.3.horizontal", isActive: isDropTargetRoot) {
                filters.goToFolder(Folder.rootID)
                router.navigateFromSidebar()
            }
            .dropDestination(for: DragPayload.self) { items, _ in
                handleDrop(items, onto: Folder.rootID)
            } isTargeted: { isDropTargetRoot = $0 }
            .accessibilityIdentifier("folder-all")

            ForEach(store.folderTree.children) { folder in
                FolderItemView(folder: folder)
            }

            SidebarButton(title: "New folder", systemImage: "plus", action: onNewFolder)
                .accessibilityIdentifier("new-folder")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("folder-controls")
    }

    private func handleDrop(_ items: [DragPayload], onto folderId: String) -> Bool {
        guard let item = items.first else { return false }
        Task {
            switch item.kind {
            case .link:
                if let link = store.link(id: item.id) ?? store.links(for: filters.query)?.first(where: { $0.id == item.id }) {
                    await store.moveToFolder(link, folderId: folderId)
                }
            case .folder:
                if let folder = store.folderTree.find(id: item.id), folder.id != folderId, !folder.contains(id: folderId) {
                    do { try await store.moveFolder(folder, toParent: folderId) } catch { store.toasts.error(error) }
                }
            }
        }
        return true
    }
}

/// `SidebarFolderItem`
struct FolderItemView: View {
    let folder: Folder
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(FilterState.self) private var filters
    @State private var isTargeted = false
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var isBusy = false

    private var isSelected: Bool { filters.folderId == folder.id }
    private var containsSelection: Bool { folder.contains(id: filters.folderId) }

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarButton.rowGap) {
            SidebarButton(
                title: folder.name,
                custom: .path(CustomIcon.folder),
                isActive: isSelected || isTargeted,
                isLoading: isBusy,
                trailing: isSelected ? AnyView(optionsMenu) : nil
            ) {
                filters.goToFolder(folder.id)
                router.navigateFromSidebar()
            }
            .draggable(DragPayload(kind: .folder, id: folder.id, name: folder.name)) {
                HStack(spacing: 6) {
                    CustomIconView(d: CustomIcon.folder, size: 12)
                    Text(folder.name).font(.lsSm)
                }
                .padding(8)
                .background(Theme.Colors.gray100)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
            }
            .dropDestination(for: DragPayload.self) { items, _ in
                handleDrop(items)
            } isTargeted: { isTargeted = $0 }
            .contextMenu {
                Button { isRenaming = true } label: { Label("Rename", systemImage: "square.and.pencil") }
                moveMenu
                Button(role: .destructive) { isDeleting = true } label: { Label("Delete", systemImage: "trash") }
            }
            .accessibilityIdentifier("folder-\(folder.name)")

            if containsSelection, !folder.children.isEmpty {
                VStack(alignment: .leading, spacing: SidebarButton.rowGap) {
                    ForEach(folder.children) { child in
                        FolderItemView(folder: child)
                    }
                }
                .padding(.leading, 24)
            }
        }
        .sheet(isPresented: $isRenaming) {
            RenameFolderSheet(folder: folder)
        }
        .confirmationDialog("Delete folder \"\(folder.name)\"?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Links in this folder will be moved back to All.")
        }
    }

    /// ⋮ "Folder options" menu shown on the selected folder.
    private var optionsMenu: some View {
        Menu {
            Button { isRenaming = true } label: { Label("Rename", systemImage: "square.and.pencil") }
            moveMenu
            Button(role: .destructive) { isDeleting = true } label: { Label("Delete", systemImage: "trash") }
        } label: {
            CustomIconView(d: CustomIcon.dotsVertical, size: 14)
                .foregroundStyle(Theme.Colors.gray800)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Folder options")
    }

    /// "Move to…" — the touch equivalent of dragging folders onto each other.
    @ViewBuilder private var moveMenu: some View {
        let parentId = store.folderTree.parent(of: folder.id)?.id ?? Folder.rootID
        Menu {
            if parentId != Folder.rootID {
                Button { move(to: Folder.rootID) } label: { Label("Top level", systemImage: "line.3.horizontal") }
            }
            ForEach(store.folderTree.flattened, id: \.folder.id) { entry in
                if entry.folder.id != folder.id, !folder.contains(id: entry.folder.id), entry.folder.id != parentId {
                    Button { move(to: entry.folder.id) } label: {
                        Label(String(repeating: "  ", count: entry.depth) + entry.folder.name, systemImage: "folder.fill")
                    }
                }
            }
        } label: {
            Label("Move to…", systemImage: "arrow.right.doc.on.clipboard")
        }
    }

    private func handleDrop(_ items: [DragPayload]) -> Bool {
        guard let item = items.first else { return false }
        Task {
            isBusy = true
            defer { isBusy = false }
            switch item.kind {
            case .link:
                if let link = store.link(id: item.id) ?? store.links(for: filters.query)?.first(where: { $0.id == item.id }) {
                    await store.moveToFolder(link, folderId: folder.id)
                }
            case .folder:
                if item.id != folder.id, let dragged = store.folderTree.find(id: item.id), !dragged.contains(id: folder.id) {
                    do { try await store.moveFolder(dragged, toParent: folder.id) } catch { store.toasts.error(error) }
                }
            }
        }
        return true
    }

    private func move(to parentId: String) {
        Task {
            isBusy = true
            defer { isBusy = false }
            do { try await store.moveFolder(folder, toParent: parentId) } catch { store.toasts.error(error) }
        }
    }

    private func delete() {
        Task {
            do {
                try await store.deleteFolder(folder)
                if filters.folderId == folder.id || folder.contains(id: filters.folderId) {
                    filters.goToFolder(Folder.rootID)
                }
            } catch { store.toasts.error(error) }
        }
    }
}

/// `RenameFolderModal.jsx`
struct RenameFolderSheet: View {
    let folder: Folder
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var error: String?
    @State private var isSubmitting = false
    @FocusState private var focused: Bool

    init(folder: Folder) {
        self.folder = folder
        _name = State(initialValue: folder.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                TextField("Folder name", text: $name)
                    .font(.lsBody)
                    .submitLabel(.done)
                    .onSubmit(submit)
                    .focused($focused)
                    .padding(.horizontal, 12)
                    .frame(height: Theme.Layout.buttonHeight)
                    .overlay(
                        UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.md, bottomLeadingRadius: Theme.Radius.md)
                            .strokeBorder(error != nil ? Theme.Colors.red800 : (focused ? Theme.Colors.accent : Theme.Colors.gray200), lineWidth: focused || error != nil ? 2 : 1)
                    )
                Button(action: submit) {
                    if isSubmitting { ProgressView().tint(.white) } else { Text("Rename") }
                }
                .buttonStyle(.ls(.brand, radius: 0))
                .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: Theme.Radius.md, topTrailingRadius: Theme.Radius.md))
                .disabled(isSubmitting)
            }
            if let error {
                Text(error).font(.lsSm).foregroundStyle(Theme.Colors.red800)
            }
            Spacer()
        }
        .padding(16)
        .presentationDetents([.height(140)])
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }

    private func submit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { error = "This field is required."; return }
        isSubmitting = true
        Task {
            do {
                try await store.renameFolder(folder, to: trimmed)
                dismiss()
            } catch let e as APIError {
                error = e.field("name") ?? e.message
            } catch {
                self.error = error.localizedDescription
            }
            isSubmitting = false
        }
    }
}
