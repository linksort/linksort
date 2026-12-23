import UIKit

/// `-MockCoverImages` (with `-UITestMock`): replaces the mock links with six
/// whose covers stress `CoverImageView`. A very tall and a very wide image
/// both overflow their tile once scaled to fill it, which is how a cover used
/// to swallow the touches meant for a neighboring tile.
///
/// The order puts a plain tile directly above a tall cover, and a tile to the
/// left of a wide one, in the one-, two- and three-column grids:
///
///     1 column   2 columns        3 columns
///     Plain 1    Plain 1  Plain 2   Plain 1  Plain 2  Tall 1
///     Plain 2    Tall 1   Wide 1    Wide 1   Tall 2   Wide 2
///     Tall 1     Tall 2   Wide 2
///     …
///
/// `AsyncImage` does not go through `MockServer`'s `URLSession`, so the images
/// are generated into the temporary directory and served as `file://` URLs.
/// The links share an auto tag so that they also appear in the graph, whose
/// info panel shows the same cover.
extension MockServer {
    static let isCoverImageFixture = ProcessInfo.processInfo.arguments.contains("-MockCoverImages")

    /// Background and centre-block colors of the generated images. The UI test
    /// reads the centre of each cover from a screenshot to prove the image
    /// loaded (rather than the gradient fallback), so keep
    /// `TileHitAreaUITests` in step with these.
    private static let tallColors = (background: UIColor(red: 0.18, green: 0.22, blue: 0.28, alpha: 1), block: UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 1))
    private static let wideColors = (background: UIColor(red: 0.93, green: 0.95, blue: 0.97, alpha: 1), block: UIColor(red: 0.1, green: 0.6, blue: 0.35, alpha: 1))

    static let coverImageLinks: [[String: Any]] = {
        let tall = coverImage(named: "mock-cover-tall.png", size: CGSize(width: 400, height: 1600), colors: tallColors)
        let wide = coverImage(named: "mock-cover-wide.png", size: CGSize(width: 2400, height: 300), colors: wideColors)
        return [
            coverLink(id: "c1", title: "Cover Plain One", image: ""),
            coverLink(id: "c2", title: "Cover Plain Two", image: ""),
            coverLink(id: "c3", title: "Cover Tall One", image: tall),
            coverLink(id: "c4", title: "Cover Wide One", image: wide),
            coverLink(id: "c5", title: "Cover Tall Two", image: tall),
            coverLink(id: "c6", title: "Cover Wide Two", image: wide),
        ]
    }()

    private static func coverLink(id: String, title: String, image: String) -> [String: Any] {
        let now = "2024-09-04T18:21:07.123Z"
        return [
            "id": id, "userId": "u1", "createdAt": now, "updatedAt": now,
            "url": "https://example.com/covers/\(id)", "title": title, "description": "",
            "favicon": "", "image": image, "site": "example.com", "isFavorite": false, "folderId": "root",
            "userTags": [], "tagPaths": ["Technology"], "tagDetails": [["name": "Technology", "path": "/Technology", "confidence": 0.8]],
            "annotation": "", "isAnnotated": false, "highlights": [],
            "summary": "", "isSummarized": true, "corpus": "", "isArticle": false,
        ]
    }

    /// Writes a flat image with a block in its centre and returns its `file://`
    /// URL, or `""` (no image, so the gradient) if it could not be written.
    private static func coverImage(named name: String, size: CGSize, colors: (background: UIColor, block: UIColor)) -> String {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let block = min(size.width, size.height) / 4
        let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            colors.background.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            colors.block.setFill()
            context.fill(CGRect(x: (size.width - block) / 2, y: (size.height - block) / 2, width: block, height: block))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return url.absoluteString
        } catch {
            return ""
        }
    }
}
