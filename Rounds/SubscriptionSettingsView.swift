//
//  SubscriptionSettingsView.swift
//  Rounds
//
//  Subscription management with RevenueCat Customer Center
//

import SwiftUI
import RevenueCat
import RevenueCatUI

// MARK: - Subscription Settings View

/// View for managing subscription - Uses custom UI for reliability
struct SubscriptionSettingsView: View {
    var body: some View {
        CustomSubscriptionSettingsView()
    }
}

// MARK: - Custom Subscription Settings View

/// Alternative custom subscription management view
struct CustomSubscriptionSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var isLoading = false
    @State private var showingError = false
    @State private var errorMessage: String?
    @State private var showingPaywall = false
    @State private var didPresentCodeSheet = false

    private var subscriptionManager: SubscriptionManager { SubscriptionManager.shared }
    
    var body: some View {
        NavigationStack {
            List {
                currentPlanSection
                
                if !subscriptionManager.hasProAccess() {
                    upgradeSection
                }

                managementSection

                if subscriptionManager.isProSubscriber {
                    subscriptionDetailsSection
                }
                
                debugSection
                
                supportSection
            }
            .navigationTitle("Subscription")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .alert("Error", isPresented: $showingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "An error occurred")
            }
            .sheet(isPresented: $showingPaywall) {
                RoundsPaywallView()
            }
            .refreshable {
                await subscriptionManager.refreshCustomerInfo()
            }
            .onChange(of: scenePhase) { _, newPhase in
                // After the Apple code redemption sheet dismisses the app returns to .active.
                // Call syncPurchases() so the receipt is uploaded immediately.
                if newPhase == .active && didPresentCodeSheet {
                    didPresentCodeSheet = false
                    Task { try? await subscriptionManager.syncPurchases() }
                }
            }
        }
    }
    
    // MARK: - Current Plan Section
    
    private var currentPlanSection: some View {
        Section {
            HStack {
                Image(systemName: subscriptionManager.hasProAccess() ? "crown.fill" : "person.crop.circle")
                    .font(.title)
                    .foregroundStyle(subscriptionManager.hasProAccess() ? .yellow : .secondary)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(subscriptionManager.getSubscriptionSource())
                        .font(.headline)
                    
                    if subscriptionManager.hasProAccess() {
                        statusText
                    } else {
                        Text("Limited access")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                
                Spacer()
            }
            .padding(.vertical, 8)
        } header: {
            Text("Current Plan")
        }
    }
    
    private var statusText: some View {
        Group {
            if subscriptionManager.subscriptionStatus == .lifetime {
                Text("Lifetime Access")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if let expirationDate = subscriptionManager.getExpirationDate() {
                if subscriptionManager.willRenew() {
                    Text("Renews \(expirationDate, style: .date)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Expires \(expirationDate, style: .date)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
    
    // MARK: - Upgrade Section
    
    private var upgradeSection: some View {
        Section {
            Button {
                showingPaywall = true
            } label: {
                HStack {
                    Image(systemName: "arrow.up.circle.fill")
                        .foregroundStyle(.blue)
                    Text("Upgrade to Pro")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Upgrade")
        } footer: {
            Text("Unlock unlimited cases, advanced statistics, and priority support.")
        }
    }
    
    // MARK: - Management Section

    private var managementSection: some View {
        Section {
            Button {
                Task {
                    await restorePurchases()
                }
            } label: {
                HStack {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .foregroundStyle(.blue)
                    Text("Restore Purchases")
                    Spacer()
                    if isLoading {
                        ProgressView()
                    }
                }
            }
            .disabled(isLoading)

            if !subscriptionManager.hasProAccess() {
                Button {
                    didPresentCodeSheet = true
                    Purchases.shared.presentCodeRedemptionSheet()
                } label: {
                    HStack {
                        Image(systemName: "ticket.fill")
                            .foregroundStyle(.blue)
                        Text("Redeem Promo Code")
                        Spacer()
                    }
                }
            }

            if subscriptionManager.isProSubscriber && subscriptionManager.willRenew() {
                Link(destination: URL(string: "https://apps.apple.com/account/subscriptions")!) {
                    HStack {
                        Image(systemName: "gearshape.fill")
                            .foregroundStyle(.blue)
                        Text("Manage in App Store")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Management")
        } footer: {
            Text("Have a promo code? Tap \"Redeem Promo Code\" to apply it. Already purchased on another device? Use \"Restore Purchases\".")
        }
    }
    
    // MARK: - Subscription Details Section
    
    @ViewBuilder
    private var subscriptionDetailsSection: some View {
        if let customerInfo = subscriptionManager.customerInfo,
           let entitlement = customerInfo.entitlements[SubscriptionManager.proEntitlementID] {
            Section {
                SubscriptionDetailRow(title: "Status", value: entitlement.isActive ? "Active" : "Inactive")
                
                SubscriptionDetailRow(title: "Product", value: entitlement.productIdentifier)
                
                if let purchaseDate = entitlement.originalPurchaseDate {
                    SubscriptionDetailRow(title: "Purchase Date", value: purchaseDate.formatted(date: .long, time: .omitted))
                }
                
                if let expirationDate = entitlement.expirationDate {
                    SubscriptionDetailRow(title: "Expiration", value: expirationDate.formatted(date: .long, time: .omitted))
                }
                
                SubscriptionDetailRow(title: "Auto-Renew", value: entitlement.willRenew ? "On" : "Off")
                
                if subscriptionManager.hasBillingIssue() {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Billing issue detected")
                            .foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Details")
            }
        }
    }
    
    // MARK: - Support Section
    
    private var debugSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(subscriptionManager.getDebugInfo())
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

            // Reachable on TestFlight, not just local DEBUG builds. TestFlight
            // auto-grants Pro so beta testers get the full app, which also made
            // the free experience impossible to see — this is the escape hatch.
            // `isBetaBuild` is false in App Store builds, so the row is absent
            // there and the underlying flag is ignored even if it was left set.
            if subscriptionManager.isBetaBuild {
                Toggle(isOn: Binding(
                    get: { subscriptionManager.isSimulatingFreeUser },
                    set: { subscriptionManager.isSimulatingFreeUser = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Simulate Free User")
                        Text("See the app as a non-subscriber")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            #if DEBUG
            Text("Debug controls → triple-tap \"Rounds\" on the home screen")
                .font(.caption)
                .foregroundStyle(.secondary)
            #endif
        } header: {
            Text("Debug Info")
        } footer: {
            if subscriptionManager.isBetaBuild {
                Text("'Simulate Free User' forces the free tier so you can test paywalls and gated features. Beta builds only — App Store builds ignore it entirely. Some screens may need reopening to pick up the change.")
            } else {
                Text("Use this to verify TestFlight detection and subscription status.")
            }
        }
    }
    
    private var supportSection: some View {
        Section {
            Link(destination: URL(string: "https://braskgroup.com/rounds.html")!) {
                HStack {
                    Image(systemName: "questionmark.circle.fill")
                        .foregroundStyle(.blue)
                    Text("Subscription FAQ")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            
            Link(destination: AppLinks.terms) {
                HStack {
                    Image(systemName: "doc.text.fill")
                        .foregroundStyle(.blue)
                    Text("Terms of Use (EULA)")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Link(destination: AppLinks.privacy) {
                HStack {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(.blue)
                    Text("Privacy Policy")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Link(destination: URL(string: "mailto:support@braskgroup.com?subject=Rounds%20Subscription%20Support")!) {
                HStack {
                    Image(systemName: "envelope.fill")
                        .foregroundStyle(.blue)
                    Text("Contact Support")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Support")
        }
    }
    
    // MARK: - Functions
    
    private func restorePurchases() async {
        isLoading = true
        defer { isLoading = false }

        do {
            _ = try await subscriptionManager.restorePurchases()

            // If still no access, fall back to syncPurchases — this picks up Apple promo/offer
            // code redemptions that restorePurchases() misses (different StoreKit code path).
            if !subscriptionManager.hasProAccess() {
                _ = try await subscriptionManager.syncPurchases()
            }

            if !subscriptionManager.hasProAccess() {
                errorMessage = "We couldn't find a purchase on this Apple ID. If you bought on getrounds.app, sign in with that email. If you bought on another device, make sure you're signed in to the same Apple ID."
                showingError = true
            }
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}

// MARK: - Detail Row

struct SubscriptionDetailRow: View {
    let title: String
    let value: String
    
    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
    }
}

// MARK: - Previews

#Preview("Customer Center") {
    SubscriptionSettingsView()
}

#Preview("Custom Settings") {
    CustomSubscriptionSettingsView()
}
