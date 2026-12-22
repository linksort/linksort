import Foundation

/// HTML helpers for rendering `summary` / `corpus` fragments.
public enum HTMLUtilities {
    /// Strips `<html>`, `<head>`, `<body>` wrappers like `LinkView.jsx` does.
    public static func stripDocumentWrappers(_ html: String) -> String {
        var s = html
        for tag in ["<html>", "<head>", "<body>", "</head>", "</html>", "</body>"] {
            s = s.replacingOccurrences(of: tag, with: "", options: [.caseInsensitive])
        }
        return s
    }

    /// Converts a fragment of HTML into plain text (very rough; used for
    /// accessibility labels and fallbacks).
    public static func plainText(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let entities: [String: String] = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Minimal escaping for interpolating text into HTML.
    public static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Wraps a fragment in a full document that embeds the web app's `.prose`
    /// stylesheet. `sansSerif`/`oneRem` map to the `prose-sans-serif` and
    /// `prose-1rem` modifier classes. `highlightable` gives the fragment the
    /// `ls-article` id and the `<mark>` styles that `HighlightScript` relies on;
    /// `plain` renders the fragment as ordinary body text instead of prose (the
    /// description fallback on the link page).
    public static func proseDocument(fragment: String, sansSerif: Bool = false, oneRem: Bool = false, fontScale: Double = 1, highlightable: Bool = false, plain: Bool = false) -> String {
        var classes = plain ? ["plain"] : ["prose"]
        if sansSerif { classes.append("prose-sans-serif") }
        if oneRem { classes.append("prose-1rem") }
        let scaledFontSize = String(format: "%.2f", 16 * fontScale)
        let id = highlightable ? " id=\"ls-article\"" : ""
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>
        html { font-size: \(scaledFontSize)px; -webkit-text-size-adjust: 100%; }
        body { margin: 0; padding: 0; background: transparent; -webkit-touch-callout: none; }
        img, video, iframe { max-width: 100%; height: auto; }
        \(proseCSS)
        .prose { max-width: 100%; }
        .plain { color: #333333; font-size: 1rem; line-height: 1.5; font-family: "Inter", system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", sans-serif; word-wrap: break-word; white-space: pre-wrap; }
        \(highlightable ? HighlightScript.css : "")
        </style>
        </head>
        <body><div\(id) class="\(classes.joined(separator: " "))">\(fragment)</div></body>
        </html>
        """
    }

    /// `frontend/src/theme/prose.css`, trimmed of vendor prefixes.
    public static let proseCSS = """
    .prose {
      --color-primary: #558cff;
      --color-accent: #80a9ff;
      --color-text: #333333;
      --color-text-accent: #111111;
      --color-border: #dddddd;
      --color-code-background: #eeeeee;
      --font-sans: "Inter", system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", sans-serif;
      --font-serif: Georgia, "Source Serif Pro", serif;
      --font-mono: SFMono-Regular, Menlo, Monaco, Consolas, "Liberation Mono", "Courier New", monospace;
    }
    .prose { color: var(--color-text); font-size: 1.25rem; line-height: 1.5; font-family: var(--font-serif); word-wrap: break-word; }
    .prose.prose-sans-serif { font-family: var(--font-sans); }
    .prose.prose-1rem { font-size: 1rem; }
    .prose .message { background-color: var(--color-code-background); padding: 1rem; border-radius: 0.4rem; font-family: var(--font-sans); }
    .prose [class~="lead"] { color: var(--color-text); font-size: 1.25em; line-height: 1.6; margin-top: 1.2em; margin-bottom: 1.2em; }
    .prose a { color: var(--color-text); text-decoration: underline; font-weight: 500; text-decoration-color: var(--color-accent); text-decoration-thickness: 0.18rem; }
    .prose strong { color: var(--color-text); font-weight: 700; }
    .prose ul, .prose ol { list-style: none; margin: 0; padding: 0; }
    .prose ol > li { position: relative; padding-left: 1.75em; }
    .prose ol > li::before { content: counter(list-item) "."; position: absolute; font-weight: 400; color: var(--color-text); left: 0; }
    .prose ul > li { position: relative; padding-left: 1.75em; }
    .prose ul > li::before { content: ""; position: absolute; background-color: var(--color-text); border-radius: 50%; width: 0.375em; height: 0.375em; top: calc(0.875em - 0.1875em); left: 0.25em; }
    .prose hr { border-color: var(--color-border); border-top-width: 1px; margin-top: 3em; margin-bottom: 3em; }
    .prose blockquote { font-weight: 500; font-style: italic; color: var(--color-text); border-left: 0.5rem solid var(--color-border); margin: 1.6em 0; padding-left: 1em; }
    .prose h1 { color: var(--color-text); font-family: var(--font-sans); font-weight: 700; font-size: 2.25em; margin-top: 0; margin-bottom: 0.8888889em; line-height: 1.1111111; }
    .prose h2 { color: var(--color-text); font-family: var(--font-sans); font-weight: 700; font-size: 1.2em; margin-top: 1em; margin-bottom: 0.6em; line-height: 1.3333333; }
    .prose h3 { color: var(--color-text); font-family: var(--font-sans); font-weight: 700; font-size: 1.15em; margin-top: 1em; margin-bottom: 0.6em; line-height: 1.6; }
    .prose h4 { color: var(--color-text); font-family: var(--font-sans); font-weight: 700; margin-top: 1em; margin-bottom: 0.5em; line-height: 1.5; }
    .prose h5 { color: var(--color-text); font-family: var(--font-sans); font-weight: 700; }
    .prose figure figcaption { color: var(--color-text); font-size: 0.875em; line-height: 1.4285714; margin-top: 0.8571429em; }
    .prose code { color: var(--color-text-accent); font-weight: 600; font-size: 0.8em; background-color: var(--color-code-background); border-radius: 0.25rem; padding: 0.25rem 0.25rem 0 0.25rem; font-family: var(--font-mono); }
    .prose pre { color: inherit; background-color: var(--color-code-background); overflow-x: auto; font-size: 0.8em; font-family: var(--font-mono); line-height: 1.7142857; margin: 1.7142857em 0; border-radius: 0.5rem; padding: 0.5rem; }
    .prose pre code { background-color: transparent; border-width: 0; border-radius: 0; padding: 0; font-weight: 400; color: inherit; font-size: inherit; }
    .prose table { width: 100%; table-layout: auto; text-align: left; margin: 2em 0; font-size: 0.875em; line-height: 1.7142857; }
    .prose thead { color: var(--color-text); font-weight: 600; border-bottom: 1px solid var(--color-border); }
    .prose thead th { vertical-align: bottom; padding: 0 0.5714286em 0.5714286em 0.5714286em; }
    .prose tbody tr { border-bottom: 1px solid var(--color-border); }
    .prose tbody tr:last-child { border-bottom-width: 0; }
    .prose tbody td { vertical-align: top; padding: 0.5714286em; }
    .prose p { margin-top: 1.25em; margin-bottom: 1.25em; }
    .prose p:first-child { margin-top: 0; }
    .prose img, .prose video, .prose figure { margin-top: 2em; margin-bottom: 2em; }
    .prose figure > * { margin-top: 0; margin-bottom: 0; }
    .prose ol { margin-top: 1.25em; margin-bottom: 1.25em; }
    .prose ul { margin-top: 1.2em; margin-bottom: 1.2em; }
    .prose li { margin-bottom: 0.5em; }
    .prose > ul > li p { margin-top: 0.75em; margin-bottom: 0.5em; }
    .prose ul ul, .prose ul ol, .prose ol ul, .prose ol ol { margin-top: 0.75em; margin-bottom: 0.75em; }
    .prose hr + *, .prose h2 + *, .prose h3 + *, .prose h4 + * { margin-top: 0; }
    .prose thead th:first-child, .prose tbody td:first-child { padding-left: 0; }
    .prose thead th:last-child, .prose tbody td:last-child { padding-right: 0; }
    .prose > :first-child { margin-top: 0; }
    .prose > :last-child { margin-bottom: 0; }
    """
}
