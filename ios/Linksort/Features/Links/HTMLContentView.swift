import SwiftUI
import WebKit
import LinksortKit

/// Renders an HTML fragment with the web app's `.prose` stylesheet inside a
/// `WKWebView` that sizes itself to its content (no inner scrolling). Links open
/// in Safari.
struct HTMLContentView: View {
    let html: String
    var sansSerif = false
    var oneRem = false
    @State private var height: CGFloat = 40
    @State private var visitURL: URL?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HTMLWebView(html: HTMLUtilities.proseDocument(fragment: html, sansSerif: sansSerif, oneRem: oneRem, fontScale: fontScale), height: $height) { url in
            visitURL = url
        }
        .frame(height: height)
        .visitLink($visitURL)
    }

    private var fontScale: Double { HTMLContentView.fontScale(for: dynamicTypeSize) }

    /// Maps Dynamic Type onto the document's root font size.
    static func fontScale(for size: DynamicTypeSize) -> Double {
        switch size {
        case .xSmall: return 0.85
        case .small: return 0.9
        case .medium: return 0.95
        case .large: return 1
        case .xLarge: return 1.1
        case .xxLarge: return 1.2
        case .xxxLarge: return 1.3
        default: return 1.5
        }
    }
}

struct HTMLWebView: UIViewRepresentable {
    let html: String
    @Binding var height: CGFloat
    var onOpenURL: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.dataDetectorTypes = []
        config.userContentController.add(context.coordinator, name: "height")
        let script = WKUserScript(source: """
            (function() {
              function report() {
                var h = document.documentElement.scrollHeight || document.body.scrollHeight;
                window.webkit.messageHandlers.height.postMessage(h);
              }
              new ResizeObserver(report).observe(document.body);
              window.addEventListener('load', report);
              setTimeout(report, 50);
              setTimeout(report, 500);
            })();
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator
        web.isAccessibilityElement = false
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            web.loadHTMLString(html, baseURL: nil)
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "height")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: HTMLWebView
        var lastHTML: String?

        init(_ parent: HTMLWebView) { self.parent = parent }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "height" else { return }
            let h: CGFloat
            if let n = message.body as? NSNumber { h = CGFloat(truncating: n) } else if let d = message.body as? Double { h = d } else { return }
            let clamped = max(1, h)
            if abs(clamped - parent.height) > 1 {
                DispatchQueue.main.async { self.parent.height = clamped }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url, URLExtraction.webURL(from: url) != nil {
                parent.onOpenURL(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

/// Lightweight Markdown renderer for assistant messages: handles headings,
/// bullet/numbered lists, fenced code blocks and paragraphs; inline markdown via
/// `AttributedString(markdown:)`.
struct MarkdownText: View {
    let markdown: String
    var font: Font = .lsSm
    var color: Color = Theme.Colors.gray800

    private enum Block {
        case paragraph(String)
        case heading(Int, String)
        case bullets([String])
        case numbered([String])
        case code(String)
        case rule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                render(block)
            }
        }
        .foregroundStyle(color)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func render(_ block: Block) -> some View {
        switch block {
        case let .paragraph(text):
            inline(text).font(font).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case let .heading(level, text):
            inline(text).font(.inter(level == 1 ? 20 : (level == 2 ? 17 : 15), weight: .bold, relativeTo: .headline))
        case let .bullets(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").font(font)
                        inline(item).font(font).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case let .numbered(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(idx + 1).").font(font).monospacedDigit()
                        inline(item).font(font).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case let .code(code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(8)
            }
            .background(Theme.Colors.gray100)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
        case .rule:
            LSDivider()
        }
    }

    private func inline(_ text: String) -> Text {
        if let attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attributed)
        }
        return Text(text)
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        var bullets: [String] = []
        var numbered: [String] = []
        var code: [String]? = nil

        func flushParagraph() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
        }
        func flushLists() {
            if !bullets.isEmpty { out.append(.bullets(bullets)); bullets = [] }
            if !numbered.isEmpty { out.append(.numbered(numbered)); numbered = [] }
        }

        for rawLine in markdown.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flushParagraph(); flushLists()
                if let c = code {
                    out.append(.code(c.joined(separator: "\n")))
                    code = nil
                } else {
                    code = []
                }
                continue
            }
            if code != nil { code?.append(rawLine); continue }
            if line.isEmpty { flushParagraph(); flushLists(); continue }
            if line.hasPrefix("#") {
                flushParagraph(); flushLists()
                let level = line.prefix(while: { $0 == "#" }).count
                out.append(.heading(min(level, 3), line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if line == "---" || line == "***" { flushParagraph(); flushLists(); out.append(.rule); continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flushParagraph()
                if !numbered.isEmpty { out.append(.numbered(numbered)); numbered = [] }
                bullets.append(String(line.dropFirst(2)))
                continue
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty, line.index(after: dot) < line.endIndex, line[line.index(after: dot)] == " " {
                flushParagraph()
                if !bullets.isEmpty { out.append(.bullets(bullets)); bullets = [] }
                numbered.append(String(line[line.index(dot, offsetBy: 2)...]))
                continue
            }
            if !bullets.isEmpty, rawLine.hasPrefix("  ") { bullets[bullets.count - 1] += " " + line; continue }
            if !numbered.isEmpty, rawLine.hasPrefix("  ") { numbered[numbered.count - 1] += " " + line; continue }
            flushLists()
            paragraph.append(line)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flushParagraph(); flushLists()
        return out
    }
}
