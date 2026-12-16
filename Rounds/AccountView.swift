//
//  AccountView.swift
//  Rounds
//
//  The single, unified account hub: cross-device sync (Sign in with Apple /
//  email), Pro status, Account ID (for support & comps), and the referral
//  invite + redeem flow — all in one cohesive place.
//

import SwiftUI
import SwiftData
import AuthenticationServices
import UIKit

struct AccountView: View {
    @Environment(\.dismiss) private var dismiss

    /// Read purely so the stakes block can quote this user's real figures
    /// rather than the generic copy. Named for that single use so nobody
    /// mistakes them for the screen's data.
    @Query private var stakesStatsList: [PlayerStats]
    @Query private var stakesSchool: [LeaderboardProfile]

    private var stakesStats: PlayerStats? { stakesStatsList.first }

    /// Optional code to pre-fill (e.g. from a shared rounds://invite/CODE link).
    var initialCode: String? = nil

    private var account: AccountManager { AccountManager.shared }
    private var subscription: SubscriptionManager { SubscriptionManager.shared }

    @State private var codeEntry = ""
    @State private var isRedeeming = false
    @State private var outcome: AccountManager.RedeemOutcome?
    @State private var copiedID = false
    @State private var showingPaywall = false
    @State private var isRestoring = false
    @State private var restoreAlertTitle: String?
    @State private var restoreAlertMessage = ""
    @State private var confirmingDelete = false
    @State private var isDeleting = false
    @State private var deleteError: String?
    @State private var didTrackInviteSheet = false

    var body: some View {
        NavigationStack {
            List {
                syncSection
                proSection
                // Switch off, or no `invite` object yet: Pro members invite, everyone
                // else sees the Pro upsell. Switch on: anyone with a finished case
                // invites, and a free player with none sees nothing — not the upsell.
                if inviteVisibility == .code {
                    inviteSection
                } else if inviteVisibility == .upsell {
                    inviteUpsellSection
                }
                redeemSection
                accountIDSection
                betaSection
                deleteAccountSection
            }
            .confirmationDialog("Delete your Rounds account?",
                                isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task { await deleteAccount() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes your account, synced progress, leaderboard entry and profile on every device and on the web. It can't be undone. An App Store subscription isn't cancelled by this; manage it in Settings → Apple ID → Subscriptions.")
            }
            .alert("Couldn't delete account", isPresented: Binding(
                get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(deleteError ?? "")
            }
            .alert(restoreAlertTitle ?? "", isPresented: Binding(
                get: { restoreAlertTitle != nil }, set: { if !$0 { restoreAlertTitle = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(restoreAlertMessage)
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingPaywall) {
                RoundsPaywallView()
            }
            .task {
                if let initialCode, codeEntry.isEmpty { codeEntry = initialCode }
                await account.refreshStatus()
                trackInviteSheetIfNeeded()
            }
        }
    }

    // MARK: - Sync & Sign In

    @ViewBuilder
    private var syncSection: some View {
        if account.isAnonymousAccount {
            Section {
                // Same stakes-first layout as the SecureAccountPromptView
                // nudge, rather than the flat warning row this used to be.
                // The nudge reads well precisely because it names the three
                // concrete consequences instead of saying "sync across
                // devices", and there's no reason this screen should be worse.
                AccountSyncStakes(
                    currentStreak: stakesStats?.currentStreak ?? 0,
                    casesPlayed: stakesStats?.gamesPlayed ?? 0,
                    hasPro: SubscriptionManager.shared.hasProAccess(),
                    schoolName: stakesSchool.first?.schoolName
                )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)

                AccountLinkingControls()
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color.clear)
            } header: {
                Label("Sync across devices", systemImage: "icloud.and.arrow.up")
            } footer: {
                Text("Takes about ten seconds. No password to remember, and your data stays exactly where it is.")
            }
        } else {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title2).foregroundStyle(.green).frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Synced & signed in").font(.body).fontWeight(.medium)
                        if let email = account.accountEmail {
                            Text(email).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Label("Sync across devices", systemImage: "icloud.and.arrow.up")
            } footer: {
                Text("Your Pro access and progress are tied to this account and will follow you to new devices.")
            }
        }
    }

    // MARK: - Delete account
    //
    // App Store Review Guideline 5.1.1(v): an app that lets people create an
    // account must let them delete it from inside the app.

    @ViewBuilder
    private var deleteAccountSection: some View {
        if !account.isAnonymousAccount {
            Section {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    HStack {
                        if isDeleting { ProgressView() }
                        Text(isDeleting ? "Deleting…" : "Delete account")
                    }
                }
                .disabled(isDeleting)
            } footer: {
                Text("Permanently removes your account and synced data.")
            }
        }
    }

    private func deleteAccount() async {
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await account.deleteAccount()
            dismiss()
        } catch {
            deleteError = "Something went wrong. Check your connection and try again, or email support from Settings."
            print("⚠️ deleteAccount error: \(error.localizedDescription)")
        }
    }

    // MARK: - Beta controls

    /// Beta-only Pro/free override, surfaced here because this is the screen
    /// you actually reach (Settings → Account). It previously lived only in
    /// SubscriptionSettingsView, which nothing links to except a row inside
    /// About — effectively undiscoverable.
    ///
    /// Absent entirely from App Store builds: `isBetaBuild` is false there and
    /// `hasProAccess()` ignores the flag regardless.
    @ViewBuilder
    private var betaSection: some View {
        if subscription.isBetaBuild {
            Section {
                Toggle(isOn: Binding(
                    get: { subscription.isSimulatingFreeUser },
                    set: { subscription.isSimulatingFreeUser = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Simulate Free User")
                        Text("Lock Pro features so you can see the free experience")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Label("Beta testing", systemImage: "hammer.fill")
            } footer: {
                Text("TestFlight auto-grants Pro to every tester, so this is the only way to check the free tier and the paywalls. Not present in App Store builds. Reopen a screen if it looks stale after toggling.")
            }
        }
    }

    // MARK: - Pro status

    @ViewBuilder
    private var proSection: some View {
        Section {
            if subscription.hasProAccess() {
                HStack(spacing: 12) {
                    Image(systemName: "crown.fill").font(.title2).foregroundStyle(.yellow).frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rounds Pro is active").font(.body).fontWeight(.medium)
                        Text(subscription.getSubscriptionSource())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button {
                    if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("Manage subscription", systemImage: "creditcard")
                }
            } else {
                Button {
                    showingPaywall = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.up.circle.fill").font(.title2).foregroundStyle(.blue).frame(width: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Upgrade to Rounds Pro").font(.body).fontWeight(.medium).foregroundStyle(.primary)
                            Text("Unlock unlimited cases, the Differential Builder & more")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }

            Button {
                Task { await restore() }
            } label: {
                HStack {
                    Label("Restore purchases", systemImage: "arrow.clockwise")
                    Spacer()
                    if isRestoring { ProgressView() }
                }
            }
            .disabled(isRestoring)
        }
    }

    /// Same flow as `SubscriptionSettingsView.restorePurchases()`: restore, then
    /// `syncPurchases()` if still not Pro (it catches Apple promo/offer code
    /// redemptions that restore misses), then tell the player how it went.
    private func restore() async {
        isRestoring = true
        defer { isRestoring = false }

        do {
            _ = try await subscription.restorePurchases()

            if !subscription.hasProAccess() {
                _ = try await subscription.syncPurchases()
            }

            if subscription.hasProAccess() {
                restoreAlertMessage = "Rounds Pro is active on this device."
                restoreAlertTitle = "Pro restored"
            } else {
                showRestoreNotFound()
            }
        } catch {
            showRestoreNotFound()
        }
    }

    private func showRestoreNotFound() {
        restoreAlertMessage = "We couldn't find a purchase on this Apple ID. If you bought on getrounds.app, sign in with that email. If you bought on another device, make sure you're signed in to the same Apple ID."
        restoreAlertTitle = "Couldn't restore purchases"
    }

    // MARK: - Invite

    private var invitesOpen: Bool { account.inviteState?.invitesOpenToAll == true }

    private var inviteVisibility: InviteSectionVisibility {
        InviteCopy.sectionVisibility(invite: account.inviteState, hasProAccess: subscription.hasProAccess())
    }

    /// Friend-side lines under Redeem. A pending outcome already prints the
    /// accepted sentence, so that line is not repeated; the deadline stays.
    private var friendStatusLines: [InviteCopy.FriendLine] {
        let pendingOutcome = outcome == .pending
        guard invitesOpen || pendingOutcome else { return [] }
        var lines = InviteCopy.friendLines(for: account.inviteState?.friendInvite)
        if !lines.contains(where: \.isDeadline),
           account.inviteState?.friendInvite?.status == "pending" || pendingOutcome,
           let deadline = InviteCopy.finishByLine(
            qualifyBy: account.inviteState?.friendInvite?.qualifyBy ?? account.acceptedQualifyBy
           ) {
            lines.append(InviteCopy.FriendLine(text: deadline, isDeadline: true))
        }
        if let outcome {
            let shown = outcome.message(
                invitesOpenToAll: invitesOpen || pendingOutcome,
                qualifyBy: account.inviteState?.friendInvite?.qualifyBy ?? account.acceptedQualifyBy
            )
            lines.removeAll { $0.text == shown }
        }
        // The redeem result uses the clock sentence. Keep the deadline line
        // under it, and don't also print the shorter accepted sentence.
        if pendingOutcome {
            lines.removeAll { $0.text == InviteCopy.pendingMessage }
        }
        return lines
    }

    private func trackInviteSheetIfNeeded() {
        guard !didTrackInviteSheet, inviteVisibility == .code else { return }
        didTrackInviteSheet = true
        AnalyticsManager.shared.track("invite_sheet_viewed", properties: [
            "is_pro": subscription.hasProAccess(),
            "invites_left": account.invitesRemaining ?? 0,
        ])
    }

    @ViewBuilder
    private var inviteSection: some View {
        Section {
            if let code = account.referralCode {
                HStack {
                    Text("Your code").foregroundStyle(.secondary)
                    Spacer()
                    Text(code)
                        .font(.system(.title3, design: .monospaced).bold())
                        .textSelection(.enabled)
                }
                if let remaining = account.invitesRemaining {
                    HStack {
                        Text("Invites left").foregroundStyle(.secondary)
                        Spacer()
                        Text("\(remaining) of \(account.maxReferrals)").fontWeight(.medium)
                    }
                }
                if invitesOpen {
                    Text(InviteCopy.openShareBody)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if invitesOpen, let earned = account.inviteState?.inviterEarnedState {
                    if earned == "earned" {
                        Text(InviteCopy.inviterEarned)
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else if earned == "thanks" {
                        Text(InviteCopy.inviterThanks)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if let shareText = account.inviteShareText {
                    ShareLink(item: shareText) {
                        Label("Share your invite", systemImage: "square.and.arrow.up")
                    }
                    .disabled((account.invitesRemaining ?? 0) == 0)
                    // ShareLink does not report how the sheet ended, so this is
                    // the open only. invite_share_completed is not sent.
                    .simultaneousGesture(TapGesture().onEnded {
                        guard (account.invitesRemaining ?? 0) > 0 else { return }
                        AnalyticsManager.shared.track("invite_share_opened")
                    })
                }
            } else if account.statusLoadFailed {
                // Previously any failure left this spinning forever: the error
                // was swallowed, referralCode stayed nil, and there was no
                // retry and nothing to tell the user what had happened.
                Button {
                    Task { await account.refreshStatus() }
                } label: {
                    HStack {
                        Label("Couldn't load your invite code", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Retry").fontWeight(.medium)
                    }
                }
            } else {
                HStack {
                    Text("Loading your invite code…").foregroundStyle(.secondary)
                    Spacer()
                    ProgressView()
                }
            }
        } header: {
            Label(InviteCopy.sectionTitle(invitesOpenToAll: invitesOpen), systemImage: "gift.fill")
        } footer: {
            Text(InviteCopy.sectionFooter(invitesOpenToAll: invitesOpen, maxReferrals: account.maxReferrals))
        }
    }

    /// Shown instead of the invite code when the user doesn't have Pro.
    ///
    /// Invites now require the inviter to have Pro — you cannot give away
    /// access you don't have. Continuing to show a code and promise "each one
    /// unlocks Rounds Pro free" to a free user advertised something that would
    /// simply fail when their friend tried to redeem it.
    private var inviteUpsellSection: some View {
        Section {
            Button {
                showingPaywall = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "gift.fill")
                        .font(.title2).foregroundStyle(.pink).frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Invite friends with Rounds Pro")
                            .font(.body).fontWeight(.medium).foregroundStyle(.primary)
                        Text("Pro members can gift Rounds Pro to \(account.maxReferrals) friends")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
        } header: {
            Label(InviteCopy.legacySectionTitle, systemImage: "gift.fill")
        }
    }

    // MARK: - Redeem

    private var redeemSection: some View {
        Section {
            TextField("Enter invite or promo code", text: $codeEntry)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))

            Button {
                Task { await redeem() }
            } label: {
                HStack {
                    Text("Redeem code")
                    Spacer()
                    if isRedeeming { ProgressView() }
                }
            }
            .disabled(isRedeeming || codeEntry.trimmingCharacters(in: .whitespaces).isEmpty)

            if let outcome {
                Text(outcome.message(
                    invitesOpenToAll: invitesOpen || outcome == .pending,
                    qualifyBy: account.inviteState?.friendInvite?.qualifyBy ?? account.acceptedQualifyBy
                ))
                    .font(.callout)
                    .foregroundStyle(outcome.succeeded ? .green : .red)
            }
            ForEach(friendStatusLines, id: \.text) { line in
                Text(line.text)
                    .font(.callout)
                    .foregroundStyle(line.isDeadline ? Color.secondary : Color.green)
            }
        } header: {
            Label("Have a code?", systemImage: "ticket.fill")
        }
    }

    private func redeem() async {
        isRedeeming = true
        outcome = nil
        outcome = await account.redeem(code: codeEntry)
        isRedeeming = false
        if outcome?.succeeded == true { codeEntry = "" }
    }

    // MARK: - Account ID (support / comps)

    private var accountIDSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: "number").font(.title2).foregroundStyle(.secondary).frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Account ID").font(.body).fontWeight(.medium)
                        if let id = account.userID {
                            Text(id)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                        } else {
                            Text("Preparing your account…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if account.userID != nil {
                        Button {
                            copyAccountID()
                        } label: {
                            Image(systemName: copiedID ? "checkmark.circle.fill" : "doc.on.doc")
                                .font(.title3)
                                .foregroundStyle(copiedID ? .green : .blue)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            Label("Support", systemImage: "lifepreserver")
        } footer: {
            Text("Share your Account ID with support to get help or Pro access.")
        }
    }

    private func copyAccountID() {
        guard let id = account.userID else { return }
        UIPasteboard.general.string = id
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { copiedID = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            withAnimation { copiedID = false }
        }
    }
}

// MARK: - Reusable linking controls (Apple + email magic link)

/// Sign in with Apple + email magic-link controls. Used in the Account hub and
/// in the one-time "secure your account" nudge so the linking UX is identical
/// everywhere.
/// Apple / email account linking.
///
/// Self-contained rather than a set of loose `List` rows. The previous version
/// emitted three sibling rows — an Apple button with zeroed insets, a bare
/// TextField, and a Button whose label was plain text — so inside a grouped
/// List the Apple button's corners clipped oddly against the section, and the
/// submit button was visually indistinguishable from the text field above it.
/// A person could not tell what was tappable.
///
/// Now: one clearly primary path (Apple), a labelled divider, then a bordered
/// field paired with a filled button that unmistakably reads as a button.
///
/// Present it in a row with cleared insets and background:
///     .listRowInsets(EdgeInsets())
///     .listRowBackground(Color.clear)
struct AccountLinkingControls: View {
    private var account: AccountManager { AccountManager.shared }

    @State private var emailEntry = ""
    @State private var codeEntry = ""
    @State private var isLinkingEmail = false
    @State private var isVerifying = false
    @State private var emailLinkSent = false
    @State private var didLink = false
    @State private var successMessage: String?
    @State private var errorMessage: String?
    @FocusState private var emailFocused: Bool
    @FocusState private var codeFocused: Bool

    private var emailIsValid: Bool {
        let t = emailEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = t.firstIndex(of: "@") else { return false }
        let domain = t[t.index(after: at)...]
        return at != t.startIndex && domain.contains(".") && !domain.hasSuffix(".")
    }

    var body: some View {
        if didLink {
            linkedConfirmation
        } else if emailLinkSent {
            codeEntryStep
        } else {
            VStack(spacing: 16) {
                if AppFeatures.signInWithAppleEnabled {
                    SignInWithAppleButton(.signIn) { request in
                        account.configureAppleRequest(request)
                    } onCompletion: { result in
                        Task { await account.handleAppleSignIn(result) }
                    }
                    .signInWithAppleButtonStyle(.black)
                    .frame(height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack(spacing: 12) {
                        Rectangle().fill(.quaternary).frame(height: 1)
                        Text("or")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Rectangle().fill(.quaternary).frame(height: 1)
                    }
                }

                VStack(spacing: 10) {
                    TextField("your@email.com", text: $emailEntry)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .autocorrectionDisabled()
                        .focused($emailFocused)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(emailFocused ? Color.accentColor : Color(.separator),
                                        lineWidth: emailFocused ? 2 : 1)
                        )

                    Button {
                        emailFocused = false
                        Task { await sendCode() }
                    } label: {
                        HStack(spacing: 8) {
                            if isLinkingEmail {
                                ProgressView().tint(.white)
                            }
                            Text(isLinkingEmail ? "Sending…" : "Email me a code")
                                .font(.body.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .foregroundStyle(.white)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(emailIsValid && !isLinkingEmail
                                      ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple],
                                                                     startPoint: .leading,
                                                                     endPoint: .trailing))
                                      : AnyShapeStyle(Color.gray.opacity(0.4)))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!emailIsValid || isLinkingEmail)
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// Shown once linking succeeds. Previously there was no success state at
    /// all — the sheet just sat there with the code still in the box, so the
    /// only way to discover it had worked was to submit again and be told the
    /// code was already used.
    private var linkedConfirmation: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.green)
            Text("You're all set")
                .font(.system(.title3, design: .rounded).weight(.bold))
            Text(successMessage ?? "Signed in. Your progress is backed up from now on.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let email = account.accountEmail {
                Text(email)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    /// Code entry. A typed code rather than a tapped link, matching the web,
    /// and because a link opened in a mail app signs in the wrong place.
    private var codeEntryStep: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(systemName: "envelope.badge.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.blue)
                Text("Check your email")
                    .font(.headline)
                Text("We sent a code to \(emailEntry). Enter it below to save your progress to your account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            TextField("Code", text: $codeEntry)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .multilineTextAlignment(.center)
                .font(.system(.title2, design: .monospaced).weight(.semibold))
                .focused($codeFocused)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(codeFocused ? Color.accentColor : Color(.separator),
                                lineWidth: codeFocused ? 2 : 1)
                )

            Button {
                codeFocused = false
                Task { await verifyCode() }
            } label: {
                HStack(spacing: 8) {
                    if isVerifying { ProgressView().tint(.white) }
                    Text(isVerifying ? "Verifying…" : "Verify and save my progress")
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .foregroundStyle(.white)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(codeEntry.count >= 4 && !isVerifying
                              ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple],
                                                             startPoint: .leading, endPoint: .trailing))
                              : AnyShapeStyle(Color.gray.opacity(0.4)))
                )
            }
            .buttonStyle(.plain)
            .disabled(codeEntry.count < 4 || isVerifying)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 16) {
                Button("Resend code") { Task { await sendCode() } }
                Button("Use a different email") {
                    emailLinkSent = false
                    codeEntry = ""
                    errorMessage = nil
                }
            }
            .font(.footnote)
            .disabled(isLinkingEmail || isVerifying)
        }
    }

    private func sendCode() async {
        isLinkingEmail = true
        errorMessage = nil
        defer { isLinkingEmail = false }
        do {
            try await account.sendEmailCode(emailEntry)
            emailLinkSent = true
        } catch {
            let text = error.localizedDescription.lowercased()
            errorMessage = text.contains("rate")
                ? "Too many requests just now. Wait a minute and try again."
                : "We couldn't send that code. Check the address and try again."
            print("⚠️ sendEmailCode error: \(error.localizedDescription)")
        }
    }

    private func verifyCode() async {
        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        let outcome = await account.verifyEmailCode(emailEntry, code: codeEntry)
        switch outcome {
        case .linked(let merged):
            // Success previously showed nothing at all. The sheet stayed put
            // with the code still in the box, so the only way to find out it
            // had worked was to submit again and be told the code was already
            // used. Confirm it explicitly, then let the parent dismiss.
            didLink = true
            successMessage = merged
                ? "Signed in. Your streak, stats and Pro access are saved to your account."
                : "Signed in. Your progress is backed up from now on."
            UINotificationFeedbackGenerator().notificationOccurred(.success)

            // Attributed to whatever prompted it. Without this we can count
            // prompts and count linked accounts, but never join the two — which
            // is the only question that tells us whether any of this worked.
            account.trackAccountLinked(method: "email")
        case .invalidCode, .error:
            errorMessage = outcome.message
        }
    }
}

#Preview {
    AccountView()
}
