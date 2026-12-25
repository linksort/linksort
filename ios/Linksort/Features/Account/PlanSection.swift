import StoreKit
import SwiftUI
import LinksortKit

/// `PlanSection.jsx`: the current plan and what can be done about it. Buying
/// opens `PaywallView`; managing opens Apple's own sheet. A subscription made
/// on linksort.com is only described.
struct PlanSection: View {
    let plan: PlanSummary
    @Environment(Store.self) private var store
    @Environment(PlusPurchases.self) private var purchases
    @State private var isPaywallOpen = false
    @State private var isManaging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Plan").font(.lsHeadingMd).foregroundStyle(Theme.Colors.gray800).accessibilityAddTraits(.isHeader)
            if plan.canBuy, purchases.isCheckingPlan {
                // The server may know of a plan that this user doesn't show yet.
                ProgressView().accessibilityIdentifier("plan-loading")
            } else if plan.canBuy, purchases.isPlanUnknown {
                paragraph("We couldn't load your plan.")
                Button("Try again") { Task { await purchases.reloadPlan() } }
                    .buttonStyle(.ls(.solid, wraps: true))
                    .accessibilityIdentifier("plan-reload")
            } else {
                details
            }
        }
        .frame(maxWidth: 400, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan-section")
        .onChange(of: plan.canBuy, initial: true) { purchases.loadOffer() }
        .paywallSheet(isPresented: $isPaywallOpen)
        .refreshingManageSubscriptions(isPresented: $isManaging)
    }

    @ViewBuilder
    private var details: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            Text(plan.name)
                .font(.lsBodySemibold)
                .foregroundStyle(Theme.Colors.gray800)
                .accessibilityIdentifier("plan-name")
            if let badge = plan.badge { label(badge.text, isProblem: badge.isProblem) }
            if plan.isSandbox { label("Sandbox") }
        }
        paragraph(plan.text).accessibilityIdentifier("plan-text")
        if let note = plan.appStoreNote {
            paragraph(note).accessibilityIdentifier("plan-app-store-note")
        }
        if plan.canManageInAppStore {
            Button("Manage subscription") { isManaging = true }
                .buttonStyle(.ls(.solid, wraps: true))
                .accessibilityIdentifier("manage-subscription")
        }
        if plan.canBuy {
            // Only the paywall says that a request was sent. On iPad this shows
            // behind it.
            if purchases.notice != .requestSent { PurchaseNotice() }
            if purchases.offer != nil, !purchases.isUnconfirmed {
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    Button(PlusPrompt.buttonTitle) { isPaywallOpen = true }
                        .buttonStyle(.ls(.brand, wraps: true))
                        .disabled(purchases.isBusy)
                        .accessibilityIdentifier("open-paywall")
                    RestoreButton()
                }
            }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.lsBody)
            .foregroundStyle(Theme.Colors.gray800)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func label(_ text: String, isProblem: Bool = false) -> some View {
        Text(text)
            .font(.lsXsMedium)
            .foregroundStyle(isProblem ? Theme.Colors.red800 : Theme.Colors.gray800)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.Colors.gray100)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }
}

extension View {
    /// Apple's sheet to change or cancel the subscription. The user is loaded
    /// again when it closes.
    func refreshingManageSubscriptions(isPresented: Binding<Bool>) -> some View {
        modifier(ManageSubscriptions(isPresented: isPresented))
    }
}

private struct ManageSubscriptions: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        content
            .manageSubscriptionsSheet(isPresented: $isPresented)
            .onChange(of: isPresented) { _, isOpen in
                guard !isOpen else { return }
                Task { _ = try? await store.refreshUser() }
            }
    }
}
