import UIKit
import SwiftUI
import LinksortKit

/// Hosts the SwiftUI share card. Kept deliberately small: no app state, no
/// caches — just the Kit's API client and Keychain, read afresh every time the
/// sheet appears (iOS keeps the extension process alive between invocations,
/// so nothing here may remember a token).
final class ShareViewController: UIViewController {
    private var model: ShareModel?

    override func viewDidLoad() {
        super.viewDidLoad()
        Theme.registerFonts()
        view.backgroundColor = .clear

        let model = ShareModel { [weak self] in self?.finish() }
        self.model = model

        // The hosting view fills the sheet so the card is laid out against the
        // real width (centred, `ShareView.cardMaxWidth` at most); the scrim
        // around it dismisses on tap.
        let host = UIHostingController(rootView: ShareView(model: model, openApp: { [weak self] in self?.openContainingApp() }))
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { await model.start(with: items) }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    /// Opens the main app via its URL scheme. Share extensions can't use
    /// `UIApplication.shared`, so walk the responder chain for `openURL:`.
    private func openContainingApp() {
        guard let url = URL(string: "\(LinksortConfig.urlScheme)://") else { return }
        let selector = Selector(("openURL:"))
        var responder: UIResponder? = self
        while let r = responder {
            if r.responds(to: selector) {
                r.perform(selector, with: url)
                break
            }
            responder = r.next
        }
        finish()
    }
}
