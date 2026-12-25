import SwiftUI
import LinksortKit

/// `SidebarTagTree.jsx`: auto-tag tree. A selected tag or any ancestor of the
/// selection is expanded.
struct TagTreeView: View {
    @Environment(Store.self) private var store

    var body: some View {
        if store.tagTree.children.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(store.has(.autoTags)
                    ? "As you save links, they will be automatically organized for you here."
                    : "\(UserFeature.autoTags.plusDescription) You can still organize links with folders and personal tags.")
                Text("Drag and drop folders on top of each other to nest them.")
            }
            .font(.lsSm)
            .foregroundStyle(Theme.Colors.gray600)
            .padding(.trailing, 16)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(store.tagTree.children) { tag in
                    TagItemView(tag: tag)
                }
            }
            .accessibilityIdentifier("auto-tag-controls")
        }
    }
}

struct TagItemView: View {
    let tag: TagNode
    @Environment(Router.self) private var router
    @Environment(FilterState.self) private var filters

    private var isSelected: Bool { filters.tagPath == tag.path }
    private var isChildSelected: Bool { filters.tagPath.hasPrefix(tag.path + "/") }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SidebarButton(title: tag.name, custom: .path(CustomIcon.tag), isActive: isSelected) {
                filters.goToTag(tag.path)
                router.navigateFromSidebar()
            }
            .accessibilityIdentifier("tag-\(tag.name)")
            if (isSelected || isChildSelected), !tag.children.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(tag.children) { child in
                        TagItemView(tag: child)
                    }
                }
                .padding(.leading, 24)
                .padding(.top, 4)
            }
        }
    }
}

/// `SidebarTagCluster.jsx`: personal tags as chips.
struct TagClusterView: View {
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(FilterState.self) private var filters

    var body: some View {
        let tags = store.user?.sortedUserTags ?? []
        if tags.isEmpty {
            Text("When you add your own tags to links, your tags will appear here.")
                .font(.lsSm)
                .foregroundStyle(Theme.Colors.gray600)
                .padding(.trailing, 16)
        } else {
            FlowLayout(spacing: 4, lineSpacing: 4) {
                ForEach(tags, id: \.self) { tag in
                    Button {
                        filters.goToUserTag(tag)
                        router.navigateFromSidebar()
                    } label: {
                        TagChip(text: tag)
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                    .strokeBorder(filters.userTag == tag ? Theme.Colors.brand300 : .clear, lineWidth: 2)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Personal tag \(tag)")
                    .accessibilityAddTraits(filters.userTag == tag ? .isSelected : [])
                }
            }
            .padding(.trailing, 16)
        }
    }
}
