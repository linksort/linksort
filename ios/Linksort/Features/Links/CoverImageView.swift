import SwiftUI
import LinksortKit

/// `CoverImage.jsx`: the link's image (fading in once loaded) or a deterministic
/// two-color gradient hashed from the link id.
struct CoverImageView: View {
    let link: Link
    var showSkeletonFallback = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if link.image.isEmpty {
                    GradientFallback(id: link.id)
                } else if let url = URL(string: link.image) {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeIn(duration: 0.4))) { phase in
                        switch phase {
                        case let .success(image):
                            image.resizable().scaledToFill()
                                .transition(.opacity)
                        case .failure:
                            GradientFallback(id: link.id)
                        default:
                            if showSkeletonFallback { SkeletonView(cornerRadius: 0) } else { Color.white }
                        }
                    }
                } else {
                    GradientFallback(id: link.id)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            // Clipping only hides what `scaledToFill` leaves outside the frame;
            // the overflow would still take touches meant for whatever it
            // covers (a neighboring tile's controls, for a very tall image).
            .contentShape(Rectangle())
        }
        .accessibilityHidden(true)
    }
}

struct GradientFallback: View {
    let id: String

    var body: some View {
        let spec = CoverGradient.spec(for: id)
        let points = CoverGradient.unitPoints(forCSSAngle: spec.angleDegrees)
        LinearGradient(
            colors: [Theme.coverGradientColors[spec.startIndex], Theme.coverGradientColors[spec.endIndex]],
            startPoint: UnitPoint(x: points.start.x, y: points.start.y),
            endPoint: UnitPoint(x: points.end.x, y: points.end.y)
        )
    }
}

/// `LinkItemFavicon.jsx`: 1.3rem favicon with the globe fallback.
struct FaviconView: View {
    let favicon: String
    var size: CGFloat = 20.8

    var body: some View {
        Group {
            if let url = URL(string: favicon), !favicon.isEmpty {
                AsyncImage(url: url) { phase in
                    if case let .success(image) = phase {
                        image.resizable().scaledToFit()
                    } else {
                        globe
                    }
                }
            } else {
                globe
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// `/globe.png` fallback; an SF Symbol if the asset is unavailable.
    @ViewBuilder private var globe: some View {
        if let ui = UIImage(named: "globe") {
            Image(uiImage: ui).resizable().scaledToFit()
        } else {
            Image(systemName: "globe").resizable().scaledToFit().foregroundStyle(Theme.Colors.gray500)
        }
    }
}
