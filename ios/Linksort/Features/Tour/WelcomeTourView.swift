import SwiftUI
import LinksortKit

/// First-run walkthrough replacing the web app's Shepherd tour (`hooks/tour.js`).
/// Four steps: New Link, filters, auto tags, folders. Dismissing marks
/// `hasSeenWelcomeTour` on the server.
struct WelcomeTourView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    @State private var step = 0

    private struct Step {
        let icon: String
        let custom: String?
        let title: String
        let text: String
    }

    private var steps: [Step] { [
        Step(icon: "plus", custom: nil, title: "Welcome to Linksort!",
             text: "Use the blue + button in the upper right to save new links. It's most useful when you have a URL that you're ready to copy-paste in. You can also save from any app with the Share Sheet, or from Safari with the Linksort extension."),
        Step(icon: "line.3.horizontal.decrease.circle", custom: nil, title: "Search, sort, group and filter",
             text: "Open the navigation panel to search, sort, group, and filter your links with these controls."),
        store.access(to: .autoTags) == .allowed
            ? Step(icon: "tag", custom: CustomIcon.tag, title: "Auto tags",
                   text: "As you save links, they will be automatically tagged based on their content and organized for you in the Auto Tags section.")
            : Step(icon: "tag", custom: CustomIcon.tag, title: "Tags",
                   text: "Add personal tags to your links to find them again quickly. \(store.has(.autoTags) ? "Linksort can also tag new links for you if you allow AI." : "Linksort Plus also tags new links for you.")"),
        Step(icon: "folder.fill", custom: CustomIcon.folder, title: "Folders",
             text: "Finally, you can create folders to organize your links the way you want. Drag links onto folders, or use the folder button on each link."),
    ] }

    var body: some View {
        VStack(spacing: 24) {
            HStack {
                LogoView()
                Spacer()
                Button("Skip") { dismiss() }
                    .buttonStyle(.ls(.ghost, size: .sm))
            }
            Spacer()
            let s = steps[step]
            Group {
                if let custom = s.custom {
                    CustomIconView(d: custom, size: 44)
                } else {
                    Image(systemName: s.icon).font(.system(size: 44, weight: .semibold))
                }
            }
            .foregroundStyle(Theme.Colors.brand500)
            .frame(width: 96, height: 96)
            .background(Theme.Colors.brand25)
            .clipShape(Circle())
            Text(s.title)
                .font(.lsHeadingLg)
                .foregroundStyle(Theme.Colors.gray800)
                .multilineTextAlignment(.center)
            Text(s.text)
                .font(.lsBody)
                .foregroundStyle(Theme.Colors.gray800)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Spacer()
            HStack(spacing: 6) {
                ForEach(0..<steps.count, id: \.self) { i in
                    Circle().fill(i == step ? Theme.Colors.brand500 : Theme.Colors.gray200).frame(width: 8, height: 8)
                }
            }
            .accessibilityLabel("Step \(step + 1) of \(steps.count)")
            Button(step == steps.count - 1 ? "Done" : (step == 0 ? "Got it" : "Next")) {
                if step < steps.count - 1 {
                    withAnimation { step += 1 }
                } else {
                    dismiss()
                }
            }
            .buttonStyle(.ls(.brand, fullWidth: true))
            .frame(maxWidth: 420)
        }
        .padding(24)
        .background(Color.white)
        .accessibilityIdentifier("welcome-tour")
    }
}
