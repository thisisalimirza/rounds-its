//
//  PaywallView.swift
//  Rounds
//
//  RevenueCat-backed Rounds Pro paywall with StoreKit introductory-offer support.
//

import SwiftUI
import RevenueCat

struct RoundsPaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("hasSeenRetentionOffer") private var hasSeenRetentionOffer = false
    @State private var completedPurchase = false
    @State private var showingRetentionOffer = false

    var onPurchaseCompleted: ((CustomerInfo) -> Void)?
    var onRestoreCompleted: ((CustomerInfo) -> Void)?

    init(
        onPurchaseCompleted: ((CustomerInfo) -> Void)? = nil,
        onRestoreCompleted: ((CustomerInfo) -> Void)? = nil
    ) {
        self.onPurchaseCompleted = onPurchaseCompleted
        self.onRestoreCompleted = onRestoreCompleted
    }

    var body: some View {
        NavigationStack {
            CustomRoundsPaywallView(
                onPurchaseCompleted: { customerInfo in
                    completedPurchase = true
                    onPurchaseCompleted?(customerInfo)
                },
                onRestoreCompleted: { customerInfo in
                    onRestoreCompleted?(customerInfo)
                    if SubscriptionManager.shared.hasProAccess() {
                        completedPurchase = true
                    }
                }
            )
            .navigationTitle("Rounds Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: handleDismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .symbolRenderingMode(.hierarchical)
                    }
                }
            }
            .onAppear {
                AnalyticsManager.shared.trackPaywallViewed(source: "app")
            }
        }
        .sheet(isPresented: $showingRetentionOffer) {
            RetentionOfferView()
        }
    }

    private func handleDismiss() {
        let shouldShowRetention = !completedPurchase
            && !hasSeenRetentionOffer
            && !SubscriptionManager.shared.isProUser

        if shouldShowRetention {
            hasSeenRetentionOffer = true
            showingRetentionOffer = true
        } else {
            dismiss()
        }
    }
}

/// The live paywall. The introductory period comes from the StoreKit product,
/// so changing its App Store Connect duration does not require a Swift copy edit.
struct CustomRoundsPaywallView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var offerings: Offerings?
    @State private var selectedPackage: Package?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingError = false
    @State private var showingSuccess = false
    @State private var introEligibility: IntroEligibilityStatus = .unknown
    @State private var eligibilityProductIdentifier: String?

    var onPurchaseCompleted: ((CustomerInfo) -> Void)?
    var onRestoreCompleted: ((CustomerInfo) -> Void)?

    init(
        onPurchaseCompleted: ((CustomerInfo) -> Void)? = nil,
        onRestoreCompleted: ((CustomerInfo) -> Void)? = nil
    ) {
        self.onPurchaseCompleted = onPurchaseCompleted
        self.onRestoreCompleted = onRestoreCompleted
    }

    private var subscriptionManager: SubscriptionManager { SubscriptionManager.shared }

    private var annualPackage: Package? {
        offerings?.current?.availablePackages.first(where: Self.isAnnual)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                headerSection
                featuresSection
                packagesSection
                purchaseButton
                restoreButton
                legalSection
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
        .task {
            await loadOfferings()
        }
        .alert("Error", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "An error occurred")
        }
        .alert("Welcome to Rounds Pro!", isPresented: $showingSuccess) {
            Button("Continue") { dismiss() }
        }
    }

    private var headerSection: some View {
        VStack(spacing: 10) {
            Image(systemName: "cross.case.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.blue)
                .padding(.bottom, 3)

            Text("500+ Step 1 cases")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .lineLimit(2)

            if let annualPackage {
                Text("A full year for \(annualPackage.localizedPriceString).")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            Text("Focused two-minute practice between your Qbank blocks.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
    }

    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            PaywallFeatureRow(
                icon: "book.closed.fill",
                title: "First Aid-aligned cases",
                description: "Build a daily Step 1 practice habit with short clinical cases."
            )
            PaywallFeatureRow(
                icon: "eye.slash.fill",
                title: "Reveal clues as you go",
                description: "Work through the case before seeing the diagnosis."
            )
            PaywallFeatureRow(
                icon: "point.3.connected.trianglepath.dotted",
                title: "Practice clinical reasoning",
                description: "Work on differentials and clinical scores."
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var packagesSection: some View {
        if let offering = offerings?.current {
            VStack(spacing: 10) {
                ForEach(offering.availablePackages, id: \.identifier) { package in
                    PaywallPackageCard(
                        package: package,
                        isSelected: selectedPackage?.identifier == package.identifier,
                        detailText: detailText(for: package)
                    ) {
                        select(package)
                    }
                }
            }
        } else if isLoading {
            ProgressView()
                .padding()
        }
    }

    private var purchaseButton: some View {
        Button {
            Task { await purchaseSelectedPackage() }
        } label: {
            Group {
                if isLoading {
                    ProgressView().tint(.white)
                } else {
                    Text(isSelectedAnnualTrialEligible ? "Start free trial" : "Continue")
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(selectedPackage == nil ? Color.gray : Color.blue)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .disabled(selectedPackage == nil || isLoading)
    }

    private var restoreButton: some View {
        Button("Restore Purchases") {
            Task { await restorePurchases() }
        }
        .font(.subheadline)
        .foregroundStyle(.blue)
        .disabled(isLoading)
    }

    private var legalSection: some View {
        VStack(spacing: 9) {
            Text(subscriptionDisclosure)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 16) {
                Link("Terms of Use (EULA)", destination: AppLinks.terms)
                Text("•")
                Link("Privacy Policy", destination: AppLinks.privacy)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private var isSelectedAnnualTrialEligible: Bool {
        guard let selectedPackage, Self.isAnnual(selectedPackage) else { return false }
        return isTrialEligible(selectedPackage)
    }

    private var subscriptionDisclosure: String {
        guard let package = selectedPackage else {
            return "Subscriptions renew automatically unless canceled in your App Store account settings."
        }

        if package.packageType == .lifetime {
            return "Rounds Pro Lifetime — \(package.localizedPriceString), one-time purchase. Nothing renews."
        }

        let price = package.localizedPriceString
        let cycle = Self.periodText(package.storeProduct.subscriptionPeriod)

        if isTrialEligible(package), let trial = trialText(for: package) {
            return "Rounds Pro Annual — \(trial). The subscription renews yearly until canceled in App Store settings."
        }

        return "Rounds Pro Annual — \(price) per \(cycle), billed yearly until canceled. Manage or cancel in App Store settings."
    }

    private func detailText(for package: Package) -> String {
        if package.packageType == .lifetime {
            return "One-time purchase"
        }
        if isTrialEligible(package), let trial = trialText(for: package) {
            return trial
        }
        return "\(package.localizedPriceString) / \(Self.periodText(package.storeProduct.subscriptionPeriod))"
    }

    private func trialText(for package: Package) -> String? {
        guard Self.isAnnual(package),
              let offer = package.storeProduct.introductoryDiscount,
              offer.type == .introductory,
              offer.paymentMode == .freeTrial else {
            return nil
        }

        let period = offer.subscriptionPeriod
        let value = period.value * max(offer.numberOfPeriods, 1)
        let duration = Self.periodText(period, value: value)
        let billingPeriod = Self.periodText(package.storeProduct.subscriptionPeriod)
        return "\(duration) free, then \(package.localizedPriceString)/\(billingPeriod)"
    }

    private func isTrialEligible(_ package: Package) -> Bool {
        guard Self.isAnnual(package),
              let offer = package.storeProduct.introductoryDiscount,
              offer.type == .introductory,
              offer.paymentMode == .freeTrial else {
            return false
        }
        return eligibilityProductIdentifier == package.storeProduct.productIdentifier
            && introEligibility == .eligible
    }

    private func select(_ package: Package) {
        selectedPackage = package
        eligibilityProductIdentifier = nil
        introEligibility = .unknown
        Task { await refreshTrialEligibility(for: package) }
    }

    private func refreshTrialEligibility(for package: Package) async {
        guard Self.isAnnual(package),
              let offer = package.storeProduct.introductoryDiscount,
              offer.type == .introductory,
              offer.paymentMode == .freeTrial else {
            return
        }

        let productIdentifier = package.storeProduct.productIdentifier
        eligibilityProductIdentifier = productIdentifier
        introEligibility = .unknown

        // Unknown eligibility stays on normal-price copy; only Apple's positive
        // eligibility result unlocks the trial claim on the paywall.
        let result = await Purchases.shared.checkTrialOrIntroDiscountEligibility(
            product: package.storeProduct
        )
        guard selectedPackage?.storeProduct.productIdentifier == productIdentifier else { return }
        introEligibility = result
    }

    private func loadOfferings() async {
        isLoading = true
        defer { isLoading = false }

        do {
            offerings = try await subscriptionManager.fetchOfferings()
            guard let offering = offerings?.current else { return }
            let initialPackage = offering.availablePackages.first(where: Self.isAnnual)
                ?? offering.availablePackages.first
            if let initialPackage {
                select(initialPackage)
            }
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func purchaseSelectedPackage() async {
        guard let package = selectedPackage else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            let customerInfo = try await subscriptionManager.purchase(package: package)
            onPurchaseCompleted?(customerInfo)
            showingSuccess = true
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func restorePurchases() async {
        isLoading = true
        defer { isLoading = false }

        do {
            var customerInfo = try await subscriptionManager.restorePurchases()
            if !subscriptionManager.hasProAccess() {
                customerInfo = try await subscriptionManager.syncPurchases()
            }

            if subscriptionManager.hasProAccess() {
                onRestoreCompleted?(customerInfo)
                showingSuccess = true
            } else {
                errorMessage = "No previous purchases found. If you redeemed a promo code, make sure it was applied in the App Store and try again."
                showingError = true
            }
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private nonisolated static func isAnnual(_ package: Package) -> Bool {
        package.identifier.localizedCaseInsensitiveContains("yearly")
            || package.packageType == .annual
    }

    private static func periodText(_ period: SubscriptionPeriod?) -> String {
        guard let period else { return "billing period" }
        return periodText(period, value: period.value)
    }

    private static func periodText(_ period: SubscriptionPeriod, value: Int) -> String {
        let unit: String
        switch period.unit {
        case .day: unit = value == 1 ? "day" : "days"
        case .week: unit = value == 1 ? "week" : "weeks"
        case .month: unit = value == 1 ? "month" : "months"
        case .year: unit = value == 1 ? "year" : "years"
        @unknown default: unit = "periods"
        }
        return value == 1 ? unit : "\(value) \(unit)"
    }
}

struct PaywallFeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.blue)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct PaywallPackageCard: View {
    let package: Package
    let isSelected: Bool
    let detailText: String
    let onTap: () -> Void

    private var planTitle: String {
        switch package.packageType {
        case .annual: return "Annual"
        case .lifetime: return "Lifetime"
        case .monthly: return "Monthly"
        case .sixMonth: return "6 months"
        case .threeMonth: return "3 months"
        case .twoMonth: return "2 months"
        case .weekly: return "Weekly"
        default: return package.storeProduct.localizedTitle
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? .blue : .secondary)

                VStack(alignment: .leading, spacing: 5) {
                    Text(planTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(detailText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Text(package.localizedPriceString)
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Color.blue.opacity(0.08) : Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? Color.blue : Color.clear, lineWidth: 2)
            }
        }
        .buttonStyle(.plain)
    }
}

#Preview("Rounds paywall") {
    RoundsPaywallView()
}
