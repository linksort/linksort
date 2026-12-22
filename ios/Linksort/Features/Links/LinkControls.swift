import SwiftUI
import SafariServices
import LinksortKit

/// Shared link operations (`useLinkOperations`).
@MainActor
struct LinkActions {
    let store: Store
    let router: Router

    func copyLink(_ link: Link) {
        UIPasteboard.general.string = link.url
        store.toasts.success("Copied URL to clipboard")
    }

    func delete(_ link: Link) async {
        do {
            try await store.deleteLink(id: link.id)
            if case let .linkDetail(id) = router.current, id == link.id { router.pop() }
            else if case let .linkEdit(id) = router.current, id == link.id { router.pop() }
        } catch {}
    }
}

/// `LinkItemFolderMenuList.jsx` as nested native menus: tapping a folder with
/// children drills in; "Add to Folder: X" adds to a parent; "Remove from Folder".
struct FolderPickerMenuContent: View {
    let link: Link
    let folderTree: Folder
    let onMove: (String) -> Void

    private var currentFolderName: String {
        link.isInFolder ? folderTree.resolveName(for: link.folderId, fallback: "") : ""
    }

    var body: some View {
        if folderTree.children.isEmpty {
            Text("You haven't added any folders yet")
        } else {
            ForEach(folderTree.children) { folder in
                FolderMenuNode(folder: folder, link: link, onMove: onMove)
            }
        }
        if link.isInFolder, !currentFolderName.isEmpty {
            Divider()
            Button { onMove(Folder.rootID) } label: {
                Label("Remove from Folder: \(currentFolderName)", systemImage: "xmark")
            }
        }
    }
}

private struct FolderMenuNode: View {
    let folder: Folder
    let link: Link
    let onMove: (String) -> Void

    var body: some View {
        if folder.children.isEmpty {
            Button { onMove(folder.id) } label: {
                if folder.id == link.folderId {
                    Label(folder.name, systemImage: "checkmark.circle.fill")
                } else {
                    Label(folder.name, systemImage: "folder.fill")
                }
            }
        } else {
            Menu {
                Button { onMove(folder.id) } label: {
                    Label("Add to Folder: \(folder.name)", systemImage: folder.id == link.folderId ? "checkmark.circle.fill" : "plus")
                }
                Divider()
                ForEach(folder.children) { child in
                    FolderMenuNode(folder: child, link: link, onMove: onMove)
                }
            } label: {
                Label(folder.name, systemImage: folder.id == link.folderId ? "checkmark.circle.fill" : "folder.fill")
            }
        }
    }
}

/// `LinkItemControls.jsx`: Folder picker · Favorite · View details · Copy link · More.
struct LinkItemControls: View {
    let link: Link
    var buttonColor: LSButtonVariant = .solid
    var folderIconTrailing = false

    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @State private var isFavoriting = false
    @State private var confirmDelete = false

    private var currentFolderName: String { store.folderName(link.folderId, fallback: "") }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                FolderPickerMenuContent(link: link, folderTree: store.folderTree) { folderId in
                    Task { await store.moveToFolder(link, folderId: folderId) }
                }
            } label: {
                if link.isInFolder, !currentFolderName.isEmpty {
                    HStack(spacing: 6) {
                        if !folderIconTrailing { CustomIconView(d: CustomIcon.folder, size: 14) }
                        Text(currentFolderName).lineLimit(1).truncationMode(.tail)
                        if folderIconTrailing { CustomIconView(d: CustomIcon.folder, size: 14) }
                    }
                    .font(.lsSmSemibold)
                    .foregroundStyle(Theme.Colors.gray800)
                    .padding(.horizontal, 12)
                    .frame(height: Theme.Layout.buttonHeightSm)
                    .frame(maxWidth: 192)
                    .background(Theme.Colors.gray100)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                } else {
                    CustomIconView(d: CustomIcon.folder, size: 14)
                        .foregroundStyle(Theme.Colors.gray800)
                        .frame(width: Theme.Layout.buttonHeightSm, height: Theme.Layout.buttonHeightSm)
                        .background(Theme.Colors.gray100)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                }
            }
            .accessibilityLabel(link.isInFolder ? "Folder: \(currentFolderName)" : "Add to folder")

            LSIconButton(systemImage: link.isFavorite ? "star.fill" : "star", label: "Favorite link", variant: buttonColor, size: .sm, isLoading: isFavoriting) {
                isFavoriting = true
                Task {
                    await store.toggleFavorite(link)
                    isFavoriting = false
                }
            }
            .accessibilityAddTraits(link.isFavorite ? .isSelected : [])

            LSIconButton(systemImage: "eye", label: "View details", variant: buttonColor, size: .sm) {
                router.showLink(link.id)
            }

            LSIconButton(systemImage: "link", label: "Copy link", variant: buttonColor, size: .sm) {
                LinkActions(store: store, router: router).copyLink(link)
            }

            Menu {
                Button { router.editLink(link.id) } label: { Label("Edit", systemImage: "square.and.pencil") }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            } label: {
                CustomIconView(d: CustomIcon.dotsVertical, size: 14)
                    .foregroundStyle(Theme.Colors.gray800)
                    .frame(width: Theme.Layout.buttonHeightSm, height: Theme.Layout.buttonHeightSm)
                    .background(Theme.Colors.gray100)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            }
            .accessibilityLabel("More")
        }
        .confirmationDialog("Delete this link?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await LinkActions(store: store, router: router).delete(link) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// `LinkControlsMenu.jsx`: single ⋮ menu (condensed rows, detail toolbar).
struct LinkControlsMenu<Label: View>: View {
    let link: Link
    @ViewBuilder let label: () -> Label

    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @State private var confirmDelete = false

    var body: some View {
        Menu {
            Button { Task { await store.toggleFavorite(link) } } label: {
                SwiftUI.Label("Favorite", systemImage: link.isFavorite ? "star.fill" : "star")
            }
            Button { LinkActions(store: store, router: router).copyLink(link) } label: {
                SwiftUI.Label("Copy link", systemImage: "link")
            }
            Button { router.showLink(link.id) } label: {
                SwiftUI.Label("View", systemImage: "eye")
            }
            Button { router.editLink(link.id) } label: {
                SwiftUI.Label("Edit", systemImage: "square.and.pencil")
            }
            Button(role: .destructive) { confirmDelete = true } label: {
                SwiftUI.Label("Delete", systemImage: "trash")
            }
            Menu {
                FolderPickerMenuContent(link: link, folderTree: store.folderTree) { folderId in
                    Task { await store.moveToFolder(link, folderId: folderId) }
                }
            } label: {
                SwiftUI.Label("Folders", systemImage: "folder.fill")
            }
        } label: {
            label()
        }
        .confirmationDialog("Delete this link?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await LinkActions(store: store, router: router).delete(link) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Opens a URL in `SFSafariViewController`.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.preferredControlTintColor = UIColor(Theme.Colors.brand500)
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

/// Presents a link's URL in Safari (in-app) when tapped.
struct VisitLinkModifier: ViewModifier {
    @Binding var url: URL?

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding(get: { url != nil }, set: { if !$0 { url = nil } })) {
            if let url {
                SafariView(url: url).ignoresSafeArea()
            }
        }
    }
}

extension View {
    func visitLink(_ url: Binding<URL?>) -> some View {
        modifier(VisitLinkModifier(url: url))
    }
}
