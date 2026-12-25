import SwiftUI
import LinksortKit

/// Where Linksort Plus is bought, in the app's one paywall. The price comes
/// from StoreKit and is the largest text. App Review also looks for the
/// period, what is included, "Restore purchases", the terms and the privacy
/// policy.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    @Environment(PlusPurchases.self) private var purchases

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(PlanSummary.plusName)
                        .font(.lsHeadingMd)
                        .foregroundStyle(Theme.Colors.gray800)
                        .accessibilityAddTraits(.isHeader)
                    if let offer = purchases.offer { price(offer) }
                    VStack(alignment: .leading, spacing: 12) {
                        included("AI assistant", "Answers questions about your links and organizes them.")
                        included("Link reviews", "Goes through what you saved and suggests where it belongs.")
                        included("Auto tags", "Tags new links for you.")
                        included("AI summaries", "Tells you what a link is about.")
                    }
                }
                .padding(24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: 560)
                .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }
        }
        .background(Color.white)
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.Colors.gray600)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(12)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("paywall-close")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("paywall")
        .interactiveDismissDisabled(purchases.isBusy)
        .onChange(of: store.user?.hasPlus == true, initial: true) { _, hasPlus in
            if hasPlus { dismiss() }
        }
    }

    private func price(_ offer: PlusProduct) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(offer.displayPrice) per \(offer.period)")
                .font(.lsHeadingXl)
                .foregroundStyle(Theme.Colors.gray800)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall-price")
            Text("Renews every \(offer.period) until you cancel.")
                .font(.lsSm)
                .foregroundStyle(Theme.Colors.gray600)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall-renewal")
        }
    }

    private func included(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.lsSmSemibold).foregroundStyle(Theme.Colors.gray800)
            Text(text).font(.lsSm).foregroundStyle(Theme.Colors.gray600)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        VStack(spacing: 12) {
            PurchaseNotice()
            if purchases.offer != nil, !purchases.isUnconfirmed {
                Button { Task { await purchases.buy() } } label: {
                    if purchases.phase == .buying { ProgressView().tint(.white) } else { Text("Subscribe") }
                }
                .buttonStyle(.ls(.brand, fullWidth: true, wraps: true))
                .disabled(purchases.isBusy)
                .accessibilityIdentifier("paywall-subscribe")
                RestoreButton(fullWidth: true)
            }
            HStack(spacing: 16) {
                SwiftUI.Link("Terms of service", destination: LinksortConfig.termsURL)
                SwiftUI.Link("Privacy policy", destination: LinksortConfig.privacyURL)
            }
            .font(.lsSm)
            .foregroundStyle(Theme.Colors.brand500)
        }
    }
}

struct RestoreButton: View {
    var fullWidth = false
    @Environment(PlusPurchases.self) private var purchases

    var body: some View {
        Button { Task { await purchases.restore() } } label: {
            if purchases.phase == .restoring { ProgressView() } else { Text("Restore purchases") }
        }
        .buttonStyle(.ls(.solid, fullWidth: fullWidth, wraps: true))
        .disabled(purchases.isBusy)
        .accessibilityIdentifier("restore-purchases")
    }
}

/// How the purchase stands, on the paywall and in Account.
struct PurchaseNotice: View {
    @Environment(PlusPurchases.self) private var purchases

    var body: some View {
        if purchases.isUnconfirmed, purchases.phase == .idle || purchases.phase == .confirming || isFailed {
            VStack(alignment: .leading, spacing: 12) {
                text("Your payment went through. Linksort Plus will appear once we confirm it. We'll keep trying.")
                    .accessibilityIdentifier("purchase-unconfirmed")
                Button { Task { await purchases.confirm() } } label: {
                    if purchases.phase == .confirming { ProgressView() } else { Text("Try again") }
                }
                .buttonStyle(.ls(.solid, size: .sm, wraps: true))
                .disabled(purchases.isBusy)
                .accessibilityIdentifier("purchase-confirm")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if purchases.phase == .waitingForApproval {
            text("Waiting for approval. Linksort Plus will turn on once the purchase is approved.")
                .accessibilityIdentifier("purchase-waiting")
        } else if case let .failed(message) = purchases.phase {
            text(message, color: Theme.Colors.red800)
                .accessibilityIdentifier("purchase-error")
        }
    }

    private var isFailed: Bool {
        if case .failed = purchases.phase { return true }
        return false
    }

    private func text(_ message: String, color: Color = Theme.Colors.gray800) -> some View {
        Text(message)
            .font(.lsSm)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func paywallSheet(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) {
            PaywallView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}
