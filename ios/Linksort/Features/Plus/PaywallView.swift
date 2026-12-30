import SwiftUI
import LinksortKit

/// Where Linksort Plus is bought, in the app's one paywall. The price comes
/// from StoreKit and is the largest text. App Review also looks for the
/// period, what is included, "Restore purchases", the terms and the privacy
/// policy.
///
/// The buttons stay at the bottom. At accessibility text sizes they and a
/// message together can be taller than the screen, so there everything
/// scrolls, with the message at the top.
///
/// It says when the account has Plus and waits to be closed. Plus turns on
/// under Apple's "You're all set", and on a real iPhone the paywall got stuck
/// when it closed itself then.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(Store.self) private var store
    @Environment(PlusPurchases.self) private var purchases

    private var everythingScrolls: Bool { dynamicTypeSize.isAccessibilitySize }
    private var ownsPlus: Bool { store.user?.ownsPlus == true }

    var body: some View {
        ScrollViewReader { scroll in
            Group { if ownsPlus { bought } else { content } }
                .onChange(of: purchases.notice) { _, notice in
                    guard everythingScrolls, notice != nil else { return }
                    withAnimation { scroll.scrollTo("top", anchor: .top) }
                }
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
        .onAppear { purchases.clearRequest() }
        .onDisappear { purchases.clearRequest() }
    }

    private var bought: some View {
        VStack(spacing: 24) {
            Text("You have Linksort Plus")
                .font(.lsHeadingMd)
                .foregroundStyle(Theme.Colors.gray800)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Button("Done") { dismiss() }
                .buttonStyle(.ls(.brand, fullWidth: true, wraps: true))
                .accessibilityIdentifier("paywall-done")
        }
        .padding(24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var content: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(PlanSummary.plusName)
                        .font(.lsHeadingMd)
                        .foregroundStyle(Theme.Colors.gray800)
                        .accessibilityAddTraits(.isHeader)
                    if everythingScrolls { PurchaseNotice() }
                    if let offer = purchases.offer { price(offer) }
                    VStack(alignment: .leading, spacing: 12) {
                        included("AI assistant", "Answers questions about your links and organizes them.")
                        included("Link reviews", "Goes through what you saved and suggests where it belongs.")
                        included("Auto tags", "Tags new links for you.")
                        included("AI summaries", "Tells you what a link is about.")
                    }
                    if everythingScrolls { VStack(spacing: 12) { actions } }
                }
                .padding(24)
                .id("top")
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            if !everythingScrolls {
                VStack(spacing: 12) {
                    PurchaseNotice()
                    actions
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: 560)
                .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.gray100).frame(height: 1) }
            }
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
            if store.user?.billing?.trialEndsAt != nil {
                Text("Your trial ends and the paid \(offer.period) starts when you subscribe.")
                    .font(.lsSm)
                    .foregroundStyle(Theme.Colors.gray600)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("paywall-trial")
            }
        }
    }

    private func included(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.lsSmSemibold).foregroundStyle(Theme.Colors.gray800)
            Text(text).font(.lsSm).foregroundStyle(Theme.Colors.gray600)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if purchases.offer != nil, !purchases.isUnconfirmed {
            Button { Task { await purchases.buy() } } label: {
                if purchases.phase == .buying { ProgressView().tint(.white) } else { Text("Subscribe") }
            }
            .buttonStyle(.ls(.brand, fullWidth: true, wraps: true))
            .disabled(purchases.isBusy || purchases.isRequestSent)
            .accessibilityIdentifier("paywall-subscribe")
            RestoreButton(fullWidth: true)
        }
        let links = everythingScrolls ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 16))
        links {
            SwiftUI.Link("Terms of service", destination: LinksortConfig.termsURL)
            SwiftUI.Link("Privacy policy", destination: LinksortConfig.privacyURL)
        }
        .font(.lsSm)
        .foregroundStyle(Theme.Colors.brand500)
        .frame(maxWidth: .infinity)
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

extension PlusPurchases {
    enum Notice: Equatable {
        case unconfirmed
        /// And what went wrong since, when restoring.
        case requestSent(error: String?)
        case failed(String)
    }

    /// What `PurchaseNotice` says.
    var notice: Notice? {
        switch phase {
        case .buying: nil
        case .restoring: isRequestSent ? .requestSent(error: nil) : nil
        case .idle, .confirming: isUnconfirmed ? .unconfirmed : isRequestSent ? .requestSent(error: nil) : nil
        case let .failed(message): isUnconfirmed ? .unconfirmed : isRequestSent ? .requestSent(error: message) : .failed(message)
        }
    }
}

/// How the purchase stands, on the paywall and in Account.
struct PurchaseNotice: View {
    @Environment(PlusPurchases.self) private var purchases

    var body: some View {
        switch purchases.notice {
        case .unconfirmed:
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
        case let .requestSent(message):
            VStack(alignment: .leading, spacing: 12) {
                text("Request sent. Linksort Plus will turn on if it's approved.")
                    .accessibilityIdentifier("purchase-requested")
                if let message { error(message) }
            }
        case let .failed(message):
            error(message)
        case nil:
            EmptyView()
        }
    }

    private func error(_ message: String) -> some View {
        text(message, color: Theme.Colors.red800)
            .accessibilityIdentifier("purchase-error")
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
    /// Put this on a view that stays when the account gets Plus, so not on
    /// `PlusPrompt`. A sheet whose view goes away can't be closed properly.
    func paywallSheet(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) {
            PaywallView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}
