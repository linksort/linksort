import SwiftUI
import WebKit
import LinksortKit

/// The native half of article highlights. Owns the `WKWebView` the page is
/// rendered in and drives `HighlightScript` (`utils/highlights.js`) through
/// `evaluateJavaScript`; the page reports back through the `ls` message handler.
/// All rects are in the web view's own coordinate space (it never scrolls
/// internally), so callers can position native overlays with them directly.
@MainActor
final class ArticleBridge {
    fileprivate weak var webView: WKWebView?
    fileprivate(set) var isLoaded = false

    /// `applyHighlights()` finished: ids in document order, and the orphans.
    var onApplied: ((_ ordered: [String], _ orphaned: [String]) -> Void)?
    /// The selection inside the article changed (`nil` when it collapsed).
    var onSelection: ((HighlightQuote?, CGRect?) -> Void)?
    /// A mark was tapped.
    var onMarkTap: ((String, CGRect) -> Void)?

    fileprivate func eval(_ js: String) async -> Any? {
        guard let webView, isLoaded else { return nil }
        return await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js) { result, _ in cont.resume(returning: result) }
        }
    }

    private func json<T: Encodable>(_ value: T) -> String {
        guard let data = try? APIClient.encoder.encode(value), let s = String(data: data, encoding: .utf8) else { return "null" }
        return s
    }

    /// Re-anchors every highlight in the page (idempotent).
    func apply(_ highlights: [Highlight]) async {
        _ = await eval("window.__ls && window.__ls.apply(\(json(highlights))); ''")
    }

    /// The current selection as a text quote, or `nil`.
    func describeSelection() async -> HighlightQuote? {
        guard let s = await eval("(window.__ls && window.__ls.describeSelection()) || ''") as? String, !s.isEmpty,
              let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HighlightQuote.self, from: data)
    }

    /// Paints a provisional mark for a quote while the server creates it.
    func paintPending(_ quote: HighlightQuote) async {
        _ = await eval("window.__ls && window.__ls.paintPending(\(json(quote))); ''")
    }

    func clearSelection() async {
        _ = await eval("window.__ls && window.__ls.clearSelection(); ''")
    }

    func setActive(_ id: String?) async {
        _ = await eval("window.__ls && window.__ls.setActive(\(id.map(json) ?? "null")); ''")
    }

    func flash(_ id: String) async {
        _ = await eval("window.__ls && window.__ls.flash(\(json(id))); ''")
    }

    /// The first mark's frame for a highlight, or `nil` when it isn't on the page.
    func markRect(_ id: String) async -> CGRect? {
        guard let s = await eval("(window.__ls && window.__ls.markRect(\(json(id)))) || ''") as? String, !s.isEmpty,
              let data = s.data(using: .utf8), let r = try? JSONDecoder().decode(JSRect.self, from: data) else { return nil }
        return r.cgRect
    }
}

private struct JSRect: Decodable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// A `WKWebView` whose text-selection edit menu offers "Highlight" and
/// "Highlight + note" (the native equivalent of `SelectionToolbar.jsx`).
final class HighlightingWebView: WKWebView {
    var hasArticleSelection: () -> Bool = { false }
    var onHighlightAction: ((_ withNote: Bool) -> Void)?

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard hasArticleSelection() else { return }
        let highlight = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.onHighlightAction?(false)
        }
        let withNote = UIAction(title: "Highlight + note", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
            self?.onHighlightAction?(true)
        }
        builder.insertChild(UIMenu(options: .displayInline, children: [highlight, withNote]), atStartOfMenu: .root)
    }
}

/// Renders the article (`.prose`, or the plain description) in a self-sizing
/// web view with highlights applied, and keeps them applied as they change.
struct ArticleWebView: UIViewRepresentable {
    let html: String
    let highlights: [Highlight]
    let bridge: ArticleBridge
    @Binding var height: CGFloat
    var onOpenURL: (URL) -> Void
    var onHighlightAction: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> HighlightingWebView {
        let config = WKWebViewConfiguration()
        config.dataDetectorTypes = []
        config.userContentController.add(context.coordinator, name: "height")
        config.userContentController.add(context.coordinator, name: HighlightScript.messageHandlerName)
        config.userContentController.addUserScript(WKUserScript(source: HighlightScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController.addUserScript(WKUserScript(source: """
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
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let web = HighlightingWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator
        web.hasArticleSelection = { [weak coordinator = context.coordinator] in coordinator?.hasSelection ?? false }
        web.onHighlightAction = { [weak coordinator = context.coordinator] withNote in coordinator?.parent.onHighlightAction(withNote) }
        web.accessibilityIdentifier = "article"
        bridge.webView = web
        return web
    }

    func updateUIView(_ web: HighlightingWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            bridge.isLoaded = false
            web.loadHTMLString(html, baseURL: nil)
        } else if bridge.isLoaded, context.coordinator.appliedHighlights != highlights {
            context.coordinator.appliedHighlights = highlights
            Task { await bridge.apply(highlights) }
        }
    }

    static func dismantleUIView(_ web: HighlightingWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "height")
        web.configuration.userContentController.removeScriptMessageHandler(forName: HighlightScript.messageHandlerName)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: ArticleWebView
        var lastHTML: String?
        var appliedHighlights: [Highlight]?
        var hasSelection = false

        init(_ parent: ArticleWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let bridge = parent.bridge
            bridge.isLoaded = true
            let highlights = parent.highlights
            appliedHighlights = highlights
            Task { await bridge.apply(highlights) }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "height":
                let h: CGFloat
                if let n = message.body as? NSNumber { h = CGFloat(truncating: n) } else if let d = message.body as? Double { h = d } else { return }
                let clamped = max(1, h)
                if abs(clamped - parent.height) > 1 {
                    DispatchQueue.main.async { self.parent.height = clamped }
                }
            case HighlightScript.messageHandlerName:
                guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
                let bridge = parent.bridge
                switch type {
                case "applied":
                    let ordered = body["ordered"] as? [String] ?? []
                    let orphaned = body["orphaned"] as? [String] ?? []
                    DispatchQueue.main.async { bridge.onApplied?(ordered, orphaned) }
                case "selection":
                    let quote = (body["quote"] as? [String: Any]).map { q in
                        HighlightQuote(
                            exact: q["exact"] as? String ?? "",
                            prefix: q["prefix"] as? String ?? "",
                            suffix: q["suffix"] as? String ?? "",
                            start: (q["start"] as? NSNumber)?.intValue ?? 0,
                            end: (q["end"] as? NSNumber)?.intValue ?? 0
                        )
                    }
                    let rect = Self.rect(from: body["rect"])
                    hasSelection = quote != nil
                    DispatchQueue.main.async { bridge.onSelection?(quote, rect) }
                case "mark":
                    guard let id = body["id"] as? String, let rect = Self.rect(from: body["rect"]) else { return }
                    DispatchQueue.main.async { bridge.onMarkTap?(id, rect) }
                default:
                    break
                }
            default:
                break
            }
        }

        private static func rect(from any: Any?) -> CGRect? {
            guard let d = any as? [String: Any] else { return nil }
            func n(_ k: String) -> CGFloat { CGFloat((d[k] as? NSNumber)?.doubleValue ?? 0) }
            return CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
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

/// `SelectionToolbar.jsx`: the pill under a text selection — "Highlight" and
/// "Highlight + note". Sits below the selection so it doesn't fight the native
/// edit menu, which appears above.
struct SelectionPill: View {
    var isBusy = false
    let onHighlight: () -> Void
    let onHighlightWithNote: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onHighlight) {
                HStack(spacing: 6) {
                    HighlighterIcon(size: 12)
                    Text("Highlight")
                }
            }
            .buttonStyle(.ls(.ghost, size: .sm, radius: 999))
            .accessibilityIdentifier("selection-highlight")
            Button(action: onHighlightWithNote) {
                LSLabel(title: "Highlight + note", systemImage: "square.and.pencil", iconSize: 12)
            }
            .buttonStyle(.ls(.ghost, size: .sm, radius: 999))
            .accessibilityIdentifier("selection-highlight-note")
        }
        .disabled(isBusy)
        .padding(4)
        .background(Color.white)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Theme.Colors.gray200, lineWidth: 1))
        .shadow(color: Theme.Shadow.pillColor, radius: Theme.Shadow.pillRadius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selection actions")
        .accessibilityIdentifier("selection-toolbar")
    }
}

/// `HighlightPopover.jsx`: shown when a mark is tapped — the note (if any),
/// then Edit note / Add note, Remove, Close.
struct HighlightPopoverView: View {
    let highlight: Highlight
    let onEdit: () -> Void
    let onRemove: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if highlight.hasNote {
                Text(highlight.note)
                    .font(.lsSm)
                    .foregroundStyle(Theme.Colors.gray800)
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No note on this highlight.")
                    .font(.lsSm)
                    .foregroundStyle(Theme.Colors.gray600)
            }
            HStack(spacing: 4) {
                Button(action: onEdit) {
                    LSLabel(title: highlight.hasNote ? "Edit note" : "Add note", systemImage: "square.and.pencil", iconSize: 11)
                }
                .buttonStyle(.ls(.ghost, size: .xs))
                .accessibilityIdentifier("popover-edit-note")
                Button(action: onRemove) {
                    LSLabel(title: "Remove", systemImage: "trash", iconSize: 11)
                }
                .buttonStyle(.ls(.ghost, size: .xs))
                .accessibilityIdentifier("popover-remove")
                Spacer(minLength: 8)
                Button("Close", action: onClose)
                    .buttonStyle(.ls(.ghost, size: .xs))
            }
        }
        .padding(12)
        .frame(minWidth: 224, maxWidth: 352, alignment: .leading)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous).strokeBorder(Theme.Colors.gray200, lineWidth: 1))
        .shadow(color: Theme.Shadow.pillColor, radius: Theme.Shadow.pillRadius)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Highlight")
        .accessibilityIdentifier("highlight-popover")
    }
}
