import SwiftUI
import LinksortKit

/// Compact Linksort-styled card: logo, spinner → big checkmark "Saved to Linksort"
/// or "Uh oh!" + message. Offers a folder picker and favorite toggle after saving.
///
/// The card always takes the full width available to the sheet, up to
/// `cardMaxWidth`, so it reads the same whatever the page title — the share
/// sheet is a one-off and shouldn't resize with its content.
struct ShareView: View {
    @Bindable var model: ShareModel
    let openApp: () -> Void

    /// Wide enough for a two-line title and the folder / favourite / Done row
    /// without feeling like a dialog; still comfortably inside an iPhone SE.
    static let cardMaxWidth: CGFloat = 420

    var body: some View {
        ZStack {
            // Scrim: transparent, but taps outside the card dismiss the sheet.
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture { model.done() }
                .accessibilityHidden(true)

            card
                .frame(maxWidth: Self.cardMaxWidth)
                .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share-card")
    }

    private var card: some View {
        VStack(spacing: 20) {
            HStack {
                LogoView(width: 80, height: 40)
                Spacer()
                Button {
                    model.done()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.Colors.gray800)
                        .frame(width: 32, height: 32)
                        .background(Theme.Colors.gray100)
                        .clipShape(Circle())
                }
                .accessibilityLabel("Cancel")
            }

            switch model.state {
            case .loading, .saving:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(Theme.Colors.brand500)
                    Text(model.state == .saving ? "Saving to Linksort…" : "Preparing…")
                        .font(.lsBody)
                        .foregroundStyle(Theme.Colors.gray600)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)

            case .signedOut:
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.Colors.brand500)
                    Text("Please sign in to the Linksort app first.")
                        .font(.lsBodySemibold)
                        .foregroundStyle(Theme.Colors.gray800)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        Button("Cancel") { model.done() }.buttonStyle(.ls(.solid))
                        Button("Open Linksort") { openApp() }.buttonStyle(.ls(.brand))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

            case let .saved(link):
                VStack(spacing: 12) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(Theme.Colors.green500)
                        .accessibilityHidden(true)
                    Text("Saved to Linksort")
                        .font(.lsHeadingMd)
                        .foregroundStyle(Theme.Colors.gray800)
                    if !link.title.isEmpty {
                        Text(link.title)
                            .font(.lsSm)
                            .foregroundStyle(Theme.Colors.gray600)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    if !link.id.isEmpty {
                        HStack(spacing: 8) {
                            Menu {
                                FolderMenu(folders: model.folders, currentFolderId: link.folderId) { id in
                                    model.cancelAutoDismiss()
                                    Task { await model.move(toFolder: id) }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    CustomIconView(d: CustomIcon.folder, size: 14)
                                    Text(link.isInFolder ? model.folders.resolveName(for: link.folderId, fallback: "Folder") : "Add to folder")
                                        .lineLimit(1)
                                }
                                .font(.lsSmSemibold)
                                .foregroundStyle(Theme.Colors.gray800)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Theme.Colors.gray100)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                            }
                            .onTapGesture { model.cancelAutoDismiss() }
                            .simultaneousGesture(TapGesture().onEnded { model.cancelAutoDismiss() })
                            .accessibilityLabel("Add to folder")

                            LSIconButton(systemImage: link.isFavorite ? "star.fill" : "star", label: "Favorite link", size: .sm, isLoading: model.isUpdating) {
                                model.cancelAutoDismiss()
                                Task { await model.toggleFavorite() }
                            }
                            if model.autoDismissCancelled {
                                Button("Done") { model.done() }.buttonStyle(.ls(.brand, size: .sm))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

            case let .error(message):
                VStack(spacing: 12) {
                    Text("😯").font(.system(size: 56)).accessibilityHidden(true)
                    Text("Uh oh!")
                        .font(.lsHeadingMd)
                        .foregroundStyle(Theme.Colors.gray800)
                    Text(message)
                        .font(.lsBody)
                        .foregroundStyle(Theme.Colors.gray800)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        if message.contains("sign in") {
                            Button("Open Linksort") { openApp() }.buttonStyle(.ls(.brand))
                        }
                        Button("Close") { model.done() }.buttonStyle(.ls(.solid))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xxl, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 20, y: 8)
        .animation(.easeInOut(duration: 0.2), value: model.state)
    }
}

/// Hierarchical folder menu for the extension (nested submenus).
private struct FolderMenu: View {
    let folders: Folder
    let currentFolderId: String
    let onPick: (String) -> Void

    var body: some View {
        if folders.children.isEmpty {
            Text("You haven't added any folders yet")
        }
        ForEach(folders.children) { folder in
            node(folder)
        }
        if currentFolderId != Folder.rootID {
            Divider()
            Button { onPick(Folder.rootID) } label: { Label("Remove from folder", systemImage: "xmark") }
        }
    }

    private func node(_ folder: Folder) -> AnyView {
        if folder.children.isEmpty {
            return AnyView(Button { onPick(folder.id) } label: {
                Label(folder.name, systemImage: folder.id == currentFolderId ? "checkmark.circle.fill" : "folder.fill")
            })
        } else {
            return AnyView(Menu {
                Button { onPick(folder.id) } label: { Label("Add to Folder: \(folder.name)", systemImage: "plus") }
                Divider()
                ForEach(folder.children) { child in node(child) }
            } label: {
                Label(folder.name, systemImage: folder.id == currentFolderId ? "checkmark.circle.fill" : "folder.fill")
            })
        }
    }
}
