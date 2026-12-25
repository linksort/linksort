import SwiftUI
import LinksortKit

/// `LinkUpdate.jsx`: edit form with Delete / Cancel / Update.
struct LinkEditView: View {
    let linkId: String

    @Environment(Store.self) private var store
    @Environment(Router.self) private var router

    @State private var form = LinkForm()
    @State private var loaded = false
    @State private var isSubmitting = false
    @State private var isDeleting = false
    @State private var confirmDelete = false
    @State private var error: APIError?

    struct LinkForm: Equatable {
        var title = ""
        var url = ""
        var description = ""
        var favicon = ""
        var image = ""
        var site = ""
        var isFavorite = false
        var userTags: [String] = []

        init() {}

        init(_ link: Link) {
            title = link.title
            url = link.url
            description = link.description
            favicon = link.favicon
            image = link.image
            site = link.site
            isFavorite = link.isFavorite
            userTags = link.userTags
        }
    }

    private var link: Link? { store.link(id: linkId) }

    var body: some View {
        Group {
            if let link {
                formBody(link)
            } else if let e = store.status(forLink: linkId).error {
                ErrorScreen(error: e) { Task { await store.fetchLink(id: linkId, force: true) } }
            } else {
                LoadingScreen()
            }
        }
        .background(Color.white)
        .task(id: linkId) {
            await store.fetchLink(id: linkId)
            if !loaded, let l = store.link(id: linkId) {
                form = LinkForm(l)
                loaded = true
            }
        }
    }

    private func formBody(_ link: Link) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                FormField(label: "Title", error: error?.field("title")) {
                    LSTextField(placeholder: "", text: $form.title, isInvalid: error?.field("title") != nil)
                }
                FormField(label: "URL", error: error?.field("url")) {
                    LSTextField(placeholder: "", text: $form.url, isInvalid: error?.field("url") != nil, mono: true, keyboard: .URL, autocapitalization: .never)
                }
                FormField(label: "Description", error: error?.field("description")) {
                    LSTextArea(placeholder: "", text: $form.description, isInvalid: error?.field("description") != nil)
                }
                FormField(label: "Favicon", error: error?.field("favicon")) {
                    LSTextField(placeholder: "", text: $form.favicon, isInvalid: error?.field("favicon") != nil, mono: true, keyboard: .URL, autocapitalization: .never)
                }
                FormField(label: "Image", error: error?.field("image")) {
                    LSTextField(placeholder: "", text: $form.image, isInvalid: error?.field("image") != nil, mono: true, keyboard: .URL, autocapitalization: .never, trailing: AnyView(
                        Button("Remove image") { form.image = "" }
                            .buttonStyle(.ls(.solid, size: .xs))
                            .disabled(form.image.isEmpty)
                    ))
                }
                FormField(label: "Site", error: error?.field("site")) {
                    LSTextField(placeholder: "", text: $form.site, isInvalid: error?.field("site") != nil)
                }
                FormField(label: "Favorite") {
                    LSSwitch(isOn: $form.isFavorite)
                }
                FormField(label: "Personal tags", error: error?.field("userTags")) {
                    TagEditor(tags: $form.userTags)
                }
                FormField(label: "Auto tags") {
                    if link.tagDetails.isEmpty {
                        Text(store.has(.autoTags) ? "No auto tags were assigned to this link." : "No auto tags on this link. \(UserFeature.autoTags.plusDescription)").font(.lsBody).foregroundStyle(Theme.Colors.gray600)
                    } else {
                        FlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(link.tagDetails, id: \.path) { TagChip(text: $0.displayLabel) }
                        }
                    }
                }
                if let general = generalError {
                    Text(general).font(.lsSm).foregroundStyle(Theme.Colors.red800)
                }
                HStack {
                    Button {
                        confirmDelete = true
                    } label: {
                        if isDeleting { ProgressView().tint(.white) } else { Text("Delete") }
                    }
                    .buttonStyle(.ls(.red))
                    .disabled(isDeleting)
                    Spacer()
                    HStack(spacing: 16) {
                        Button("Cancel") { router.replace(with: .linkDetail(link.id)) }
                            .buttonStyle(.ls(.solid))
                        Button {
                            submit(link)
                        } label: {
                            if isSubmitting { ProgressView().tint(.white) } else { Text("Update") }
                        }
                        .buttonStyle(.ls(.brand))
                        .disabled(isSubmitting)
                    }
                }
                .padding(.top, 8)
            }
            .padding(24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: Theme.Layout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog("Delete this link?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                isDeleting = true
                Task {
                    await LinkActions(store: store, router: router).delete(link)
                    isDeleting = false
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var generalError: String? {
        guard let error else { return nil }
        if case let .server(_, fields) = error { return fields["message"] }
        return error.message
    }

    private func submit(_ link: Link) {
        isSubmitting = true
        error = nil
        let req = UpdateLinkRequest(
            title: form.title,
            url: form.url,
            favicon: form.favicon,
            image: form.image,
            site: form.site,
            description: form.description,
            isFavorite: form.isFavorite,
            userTags: form.userTags
        )
        Task {
            do {
                _ = try await store.updateLink(id: link.id, req, toast: "Link updated")
                router.replace(with: .linkDetail(link.id))
            } catch let e as APIError {
                error = e
            } catch {
                self.error = .unknown(error.localizedDescription)
            }
            isSubmitting = false
        }
    }
}
