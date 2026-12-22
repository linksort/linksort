import SwiftUI
import LinksortKit

/// `LinkItem.jsx`: picks the item style and applies the staggered fade-in. In
/// the Notes & highlights view every card becomes a `LinkItemNoteCard`,
/// whatever the tiled/comfy/condensed setting is.
struct LinkItemView: View {
    let link: Link
    let index: Int
    let onVisit: (URL) -> Void

    @Environment(FilterState.self) private var filters
    @State private var appeared = false

    var body: some View {
        Group {
            if filters.annotated {
                LinkItemNoteCard(link: link, onVisit: onVisit)
            } else {
                switch filters.view {
                case .condensed: LinkItemCondensed(link: link, onVisit: onVisit)
                case .tall: LinkItemTall(link: link, onVisit: onVisit)
                case .tiles: LinkItemTile(link: link, onVisit: onVisit)
                }
            }
        }
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.25).delay(Double(min(index, 20)) * 0.03)) { appeared = true }
        }
        .draggable(DragPayload(kind: .link, id: link.id, name: link.title)) {
            HStack(spacing: 8) {
                FaviconView(favicon: link.favicon, size: 16)
                Text(link.displayTitle).font(.lsSm).lineLimit(1)
            }
            .padding(8)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(link.displayTitle)
    }
}

private func visitURL(_ link: Link, _ onVisit: (URL) -> Void) {
    if let url = URLExtraction.webURL(from: URL(string: link.url)) { onVisit(url) }
}

/// `LinkAnnotationIndicator.jsx`: a quiet highlighter glyph + count on cards
/// for links that carry a note or highlights. One line tall, so it never
/// changes a card's height.
struct LinkAnnotationIndicator: View {
    let link: Link

    var body: some View {
        let summary = link.annotationSummary
        if summary.count > 0 {
            HStack(spacing: 4) {
                HighlighterIcon(size: 14)
                Text("\(summary.count)")
                    .font(.inter(Theme.Fonts.xs, weight: .semibold, relativeTo: .caption))
            }
            .foregroundStyle(Theme.Colors.gray600)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary.label)
        }
    }
}

/// Site name + annotation indicator row shared by the tile and comfy cards.
private struct SiteRow: View {
    let link: Link
    var body: some View {
        HStack(spacing: 8) {
            Text(link.site)
                .font(.lsSm)
                .foregroundStyle(Theme.Colors.gray700)
                .lineLimit(1)
                .truncationMode(.tail)
            LinkAnnotationIndicator(link: link)
        }
    }
}

/// `LinkItemTile.jsx`: 18rem card with a 10rem cover image.
struct LinkItemTile: View {
    let link: Link
    let onVisit: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            CoverImageView(link: link)
                .frame(height: Theme.Layout.tileCoverHeight)
            Rectangle().fill(Theme.Colors.gray100).frame(height: 1)
            VStack(alignment: .leading, spacing: 0) {
                Button { visitURL(link, onVisit) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(link.displayTitle)
                            .font(.lsBodySemibold)
                            .foregroundStyle(Theme.Colors.gray800)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        SiteRow(link: link)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the link")
                Spacer(minLength: 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    LinkItemControls(link: link)
                }
                .scrollClipDisabled()
            }
            .padding(.top, 8)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .frame(height: Theme.Layout.tileHeight - Theme.Layout.tileCoverHeight - 1)
        }
        .frame(height: Theme.Layout.tileHeight)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous).strokeBorder(Theme.Colors.gray100, lineWidth: 1))
        .lsShadowSm()
    }
}

/// `LinkItemTall.jsx`: dashed border, favicon + title + site, controls.
struct LinkItemTall: View {
    let link: Link
    let onVisit: (URL) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                FaviconView(favicon: link.favicon)
                titleBlock
                Spacer(minLength: 16)
                LinkItemControls(link: link)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 16) {
                titleBlock
                ViewThatFits(in: .horizontal) {
                    HStack {
                        FaviconView(favicon: link.favicon)
                        Spacer(minLength: 16)
                        LinkItemControls(link: link).fixedSize()
                    }
                    HStack {
                        FaviconView(favicon: link.favicon)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LinkItemControls(link: link)
                        }
                        .scrollClipDisabled()
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(Theme.Colors.gray200)
        )
    }

    private var titleBlock: some View {
        Button { visitURL(link, onVisit) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(link.displayTitle)
                    .font(.lsBodySemibold)
                    .foregroundStyle(Theme.Colors.gray800)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                SiteRow(link: link)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the link")
    }
}

/// `LinkItemCondensed.jsx`: 40pt row, `gray.50` bg, bottom border, indicator + ⋮ menu.
struct LinkItemCondensed: View {
    let link: Link
    let onVisit: (URL) -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button { visitURL(link, onVisit) } label: {
                HStack(spacing: 8) {
                    FaviconView(favicon: link.favicon)
                    Text(link.displayTitle)
                        .font(.lsBody)
                        .foregroundStyle(Theme.Colors.gray800)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the link")
            HStack(spacing: 12) {
                LinkAnnotationIndicator(link: link)
                LinkControlsMenu(link: link) {
                    CustomIconView(d: CustomIcon.dotsVertical, size: 16)
                        .foregroundStyle(Theme.Colors.gray800)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More")
            }
        }
        .padding(.leading, 8)
        .frame(height: Theme.Layout.condensedRowHeight)
        .background(Theme.Colors.gray50)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.gray200).frame(height: 1) }
    }
}

/// `LinkItemNoteCard.jsx`: the card used in the Notes & highlights view — the
/// usual title row, then the link's note and every highlight as a quote with its
/// own note. Quotes open the article scrolled to that highlight.
struct LinkItemNoteCard: View {
    let link: Link
    let onVisit: (URL) -> Void

    @Environment(Router.self) private var router

    private var hasNote: Bool { !link.annotation.isEmpty }

    var body: some View {
        // Controls sit in the title row when there is room (web: `lg` and up);
        // otherwise under the notes, like the web's mobile layout.
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    titleRow
                    Spacer(minLength: 0)
                    LinkItemControls(link: link).fixedSize()
                }
                writings
            }
            VStack(alignment: .leading, spacing: 12) {
                titleRow
                writings
                ScrollView(.horizontal, showsIndicators: false) {
                    LinkItemControls(link: link)
                }
                .scrollClipDisabled()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous).strokeBorder(Theme.Colors.gray100, lineWidth: 1))
        .lsShadowSm()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-card")
    }

    /// The note (three lines) and each highlight as a quote behind a 3px
    /// `highlight.200` edge with its note beneath.
    @ViewBuilder private var writings: some View {
        if hasNote || !link.highlights.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    if hasNote {
                        Button { router.showLink(link.id) } label: {
                            Text(link.annotation)
                                .font(.lsSm)
                                .foregroundStyle(Theme.Colors.gray800)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Note: \(link.annotation)")
                        .accessibilityHint("Opens the link page")
                        .accessibilityIdentifier("note-card-note")
                    }
                    ForEach(link.highlights) { h in
                        Button { router.showLink(link.id, highlightId: h.id) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(h.exact)
                                    .font(.lsSm)
                                    .foregroundStyle(Theme.Colors.gray800)
                                    .lineLimit(3)
                                if h.hasNote {
                                    Text(h.note)
                                        .font(.lsSm)
                                        .foregroundStyle(Theme.Colors.gray700)
                                        .lineLimit(3)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .padding(.leading, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1).fill(Theme.Colors.highlight200).frame(width: 3)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Highlight: \(h.exact)\(h.hasNote ? "; note: \(h.note)" : "")")
                        .accessibilityHint("Shows the highlight in the article")
                        .accessibilityIdentifier("note-card-highlight")
                    }
                }
        }
    }

    private var titleRow: some View {
        Button { visitURL(link, onVisit) } label: {
            HStack(alignment: .center, spacing: 8) {
                FaviconView(favicon: link.favicon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.displayTitle)
                        .font(.lsBodySemibold)
                        .foregroundStyle(Theme.Colors.gray800)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(link.site)
                        .font(.lsSm)
                        .foregroundStyle(Theme.Colors.gray700)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the link")
    }
}
