//
//  SaveProgressGateView.swift
//  Rounds
//
//  The full-screen "save your progress" flow: email → code → about you → done.
//  Opened by AccountGateHost; see AccountGate for when and why.
//
//  Built on the same, already-shipping pieces as Settings → Account
//  (`sendEmailCode` / `verifyEmailCode`, which push local progress first and
//  claim the anonymous account after), so the risky part — not losing anyone's
//  history — is code that has been running in production, not new code.
//
//  Email only, deliberately. Sign in with Apple can hand back a private relay
//  address, and the point here is a real (ideally school) email; it also
//  skips the anonymous-account claim today.
//

import Combine
import SwiftUI

struct SaveProgressGateView: View {
    let startStep: AccountGate.Step
    let casesPlayed: Int
    let currentStreak: Int
    let hasPro: Bool

    private var gate: AccountGate { AccountGate.shared }
    private var account: AccountManager { AccountManager.shared }

    @State private var step: AccountGate.Step = .email

    // Email + code
    @State private var email = ""
    @State private var code = ""
    @State private var isSending = false
    @State private var isVerifying = false
    @State private var resendAvailableAt: Date = .distantPast
    @State private var now = Date()
    @State private var mergedProgress = false

    // About you
    @State private var firstName = ""
    @State private var schoolQuery = ""
    @State private var selectedSchool: MedicalSchool?
    @State private var isCustomSchool = false
    @State private var customSchoolName = ""
    @State private var schoolYear: String?
    @State private var isSaving = false

    @State private var errorMessage: String?
    @State private var shakeTrigger = 0

    @FocusState private var focus: Field?
    private enum Field { case email, code, name, school, customSchool }

    private let codeLength = 8
    private static let schoolAnchor = "gate.schoolField"
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(startStep: AccountGate.Step, casesPlayed: Int, currentStreak: Int, hasPro: Bool) {
        self.startStep = startStep
        self.casesPlayed = casesPlayed
        self.currentStreak = currentStreak
        self.hasPro = hasPro
        _step = State(initialValue: startStep)
    }

    var body: some View {
        ZStack {
            GateBackground()

            VStack(spacing: 0) {
                topBar
                ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        switch step {
                        case .email:    emailStep
                        case .code:     codeStep
                        case .aboutYou: aboutYouStep
                        case .done:     doneStep
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)))
                    .id(step)
                }
                .scrollDismissesKeyboard(.interactively)
                // Searching for a school: lift the field to the top so the
                // results land above the keyboard instead of under it.
                .onChange(of: focus) { _, field in
                    guard field == .school || field == .customSchool else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(250)) // let the keyboard rise
                        withAnimation(.easeOut(duration: 0.3)) {
                            proxy.scrollTo(Self.schoolAnchor, anchor: .top)
                        }
                    }
                }
                }
            }
        }
        .onReceive(ticker) { now = $0 }
        .onAppear(perform: prefill)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack {
            if step != .done {
                StepDots(current: step == .code ? 1 : (step == .aboutYou ? 2 : 0),
                         total: startStep == .aboutYou ? 1 : 3,
                         offset: startStep == .aboutYou ? 2 : 0)
            }
            Spacer()
            #if DEBUG
            // Debug builds only: walk the screens without sending real codes
            // or writing to the live database.
            Menu {
                Button("Email") { withAnimation { step = .email } }
                Button("Code") { withAnimation { step = .code } }
                Button("About you") { withAnimation { step = .aboutYou } }
                Button("Done") { withAnimation { step = .done } }
                Divider()
                Button("Close for this launch", role: .destructive) {
                    gate.dismissForNow(reason: "debug", step: step)
                }
            } label: {
                Image(systemName: "ladybug.fill").foregroundStyle(.secondary)
            }
            .padding(.trailing, 8)
            #endif
            if gate.allowsSkipping, step == .email || step == .aboutYou {
                Button("Not now") { gate.dismissForNow(reason: "not_now", step: step) }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .frame(height: 44)
    }

    // MARK: - Step 1: email

    private var emailStep: some View {
        VStack(spacing: 22) {
            GateHero(symbol: "icloud.and.arrow.up.fill", colors: [.blue, .purple])

            VStack(spacing: 8) {
                Text(casesPlayed > 0 ? "Lock in your progress" : "Save your progress")
                    .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Connect your email so your streak, stats and Pro follow you to any phone, and to Rounds on the web.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            stakeChips

            VStack(alignment: .leading, spacing: 10) {
                GateTextField(icon: "envelope.fill", placeholder: "you@school.edu",
                              text: $email, isFocused: focus == .email)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($focus, equals: .email)
                    .onSubmit { if emailIsValid { Task { await sendCode() } } }

                schoolEmailHint
            }

            offlineNotice

            GatePrimaryButton(title: "Send my code", busyTitle: "Sending…",
                              isBusy: isSending, isEnabled: emailIsValid && gate.isOnline) {
                Task { await sendCode() }
            }

            errorLabel

            Label("No password. We'll email you a one-time code, and we never share your email.",
                  systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(Shake(trigger: shakeTrigger))
    }

    /// What this player stands to lose, in their numbers. Hidden when there's
    /// nothing real to name.
    @ViewBuilder
    private var stakeChips: some View {
        let chips: [(String, String, Color)] = [
            currentStreak >= 1 ? ("flame.fill", "\(currentStreak)-day streak", .orange) : nil,
            casesPlayed >= 1 ? ("checkmark.seal.fill", "\(casesPlayed) case\(casesPlayed == 1 ? "" : "s")", .green) : nil,
            hasPro ? ("crown.fill", "Pro", .yellow) : nil,
        ].compactMap { $0 }

        if !chips.isEmpty {
            HStack(spacing: 8) {
                ForEach(chips, id: \.1) { chip in
                    HStack(spacing: 5) {
                        Image(systemName: chip.0).foregroundStyle(chip.2)
                        Text(chip.1).fontWeight(.semibold)
                    }
                    .font(.subheadline)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(.background.opacity(0.9)))
                    .overlay(Capsule().stroke(chip.2.opacity(0.35), lineWidth: 1))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("You're saving: " + chips.map(\.1).joined(separator: ", "))
        }
    }

    @ViewBuilder
    private var schoolEmailHint: some View {
        if AccountGate.isSchoolEmail(email) {
            Label("School email. Nice! 🎓", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.green)
                .transition(.scale.combined(with: .opacity))
        } else {
            Text("School email preferred, but any email works.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var offlineNotice: some View {
        if !gate.isOnline {
            VStack(spacing: 8) {
                Label("You're offline. Connect to save your progress.", systemImage: "wifi.slash")
                    .font(.subheadline.weight(.medium))
                Button("Keep playing for now") {
                    gate.dismissForNow(reason: "offline", step: step)
                }
                .font(.subheadline.weight(.semibold))
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.orange.opacity(0.12)))
        }
    }

    // MARK: - Step 2: code

    private var codeStep: some View {
        VStack(spacing: 22) {
            GateHero(symbol: "envelope.open.fill", colors: [.purple, .pink])

            VStack(spacing: 8) {
                Text("Check your inbox")
                    .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                (Text("We sent a code to ") + Text(email).fontWeight(.semibold))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Wrong email? Change it") {
                    withAnimation(.spring(duration: 0.4)) {
                        code = ""
                        errorMessage = nil
                        step = .email
                    }
                }
                .font(.subheadline.weight(.medium))
            }

            CodeBoxes(code: $code, length: codeLength, isFocused: focus == .code)
                .focused($focus, equals: .code)
                .onChange(of: code) { _, new in
                    let digits = String(new.filter(\.isNumber).prefix(codeLength))
                    if digits != new { code = digits }
                    if digits.count == codeLength, !isVerifying {
                        Task { await verifyCode() }
                    }
                }
                .modifier(Shake(trigger: shakeTrigger))

            offlineNotice

            GatePrimaryButton(title: "Verify", busyTitle: "Verifying…",
                              isBusy: isVerifying, isEnabled: code.count >= 6 && gate.isOnline) {
                Task { await verifyCode() }
            }

            errorLabel

            VStack(spacing: 6) {
                if now < resendAvailableAt {
                    Text("Resend code in \(Int(resendAvailableAt.timeIntervalSince(now).rounded(.up)))s")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Button("Resend code") { Task { await sendCode() } }
                        .disabled(isSending)
                }
                Text("Can't find it? Check Spam or Promotions.")
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
        }
        .onAppear { focus = .code }
    }

    // MARK: - Step 3: about you

    private var aboutYouStep: some View {
        VStack(spacing: 22) {
            GateHero(symbol: "hand.wave.fill", colors: [.orange, .pink], wave: true)

            VStack(spacing: 8) {
                Text(startStep == .aboutYou ? "Finish your profile" : "Nice to meet you!")
                    .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Tell us who you are so we can match you with your school and fit Rounds to where you are in training.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 18) {
                fieldLabel("First name")
                GateTextField(icon: "person.fill", placeholder: "First name",
                              text: $firstName, isFocused: focus == .name)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.next)
                    .focused($focus, equals: .name)
                    .onSubmit { focus = isCustomSchool ? .customSchool : .school }

                fieldLabel("Medical school")
                    .id(Self.schoolAnchor)
                schoolPicker

                fieldLabel("Year (optional)")
                yearChips
            }

            GatePrimaryButton(title: "Save and keep playing", busyTitle: "Saving…",
                              isBusy: isSaving, isEnabled: aboutYouIsValid) {
                Task { await saveAboutYou() }
            }

            errorLabel
        }
        .modifier(Shake(trigger: shakeTrigger))
    }

    @ViewBuilder
    private var schoolPicker: some View {
        if let school = selectedSchool {
            HStack(spacing: 12) {
                Image(systemName: "building.columns.fill")
                    .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 2) {
                    Text(school.name).font(.subheadline.weight(.semibold))
                    Text("\(school.stateFullName) · \(school.type.displayName)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Change") {
                    withAnimation(.spring(duration: 0.3)) {
                        selectedSchool = nil
                        schoolQuery = ""
                    }
                    focus = .school
                }
                .font(.subheadline.weight(.medium))
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.blue.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.blue.opacity(0.5), lineWidth: 1.5))
        } else if isCustomSchool {
            VStack(alignment: .leading, spacing: 8) {
                GateTextField(icon: "building.columns", placeholder: "Your school's name",
                              text: $customSchoolName, isFocused: focus == .customSchool)
                    .textInputAutocapitalization(.words)
                    .focused($focus, equals: .customSchool)
                Button("Search the list instead") {
                    withAnimation(.spring(duration: 0.3)) { isCustomSchool = false }
                    focus = .school
                }
                .font(.footnote.weight(.medium))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                GateTextField(icon: "magnifyingglass", placeholder: "Search your school",
                              text: $schoolQuery, isFocused: focus == .school)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .school)

                let results = schoolResults
                if !results.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(results) { school in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(.spring(duration: 0.3)) { selectedSchool = school }
                                focus = nil
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(school.name).font(.subheadline).foregroundStyle(.primary)
                                        Text("\(school.state) · \(school.type.displayName)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if school.id != results.last?.id { Divider().padding(.leading, 14) }
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(.separator), lineWidth: 1))
                }

                Button("My school isn't listed") {
                    withAnimation(.spring(duration: 0.3)) {
                        isCustomSchool = true
                        customSchoolName = schoolQuery
                    }
                    focus = .customSchool
                }
                .font(.footnote.weight(.medium))
            }
        }
    }

    private var schoolResults: [MedicalSchool] {
        let q = schoolQuery.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        return Array(MedicalSchoolDatabase.search(q).prefix(5))
    }

    private var yearChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AccountManager.schoolYears, id: \.self) { year in
                    let selected = schoolYear == year
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(duration: 0.25)) {
                            schoolYear = selected ? nil : year
                        }
                    } label: {
                        Text(year)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .foregroundStyle(selected ? .white : .primary)
                            .background(
                                Capsule().fill(selected
                                    ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                                    : AnyShapeStyle(Color(.secondarySystemBackground)))
                            )
                            .scaleEffect(selected ? 1.05 : 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.bottom, -10)
    }

    // MARK: - Step 4: done

    private var doneStep: some View {
        VStack(spacing: 24) {
            ConfettiCheck()
                .padding(.top, 40)

            VStack(spacing: 10) {
                Text(doneTitle)
                    .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(mergedProgress || casesPlayed > 0
                     ? "Your progress is saved to your account. Switch phones or reinstall and it'll be right here."
                     : "You're all set. Everything you play from now on is saved to your account.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.title2)
                    .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rounds is on the web too").font(.subheadline.weight(.semibold))
                    Text("Sign in at getrounds.app with the same email.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.background.opacity(0.9)))

            GatePrimaryButton(title: "Let's go", busyTitle: "", isBusy: false, isEnabled: true) {
                gate.finish()
            }
        }
    }

    private var doneTitle: String {
        let name = (account.profileDetails?.firstName ?? firstName).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "You're in!" : "You're in, \(name)!"
    }

    // MARK: - Shared pieces

    @ViewBuilder
    private var errorLabel: some View {
        if let errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
        }
    }

    private var emailIsValid: Bool {
        let t = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = t.firstIndex(of: "@"), at != t.startIndex else { return false }
        let domain = t[t.index(after: at)...]
        return domain.contains(".") && !domain.hasSuffix(".") && !t.contains(" ")
    }

    private var aboutYouIsValid: Bool {
        let nameOK = !firstName.trimmingCharacters(in: .whitespaces).isEmpty
        let schoolOK = selectedSchool != nil
            || (isCustomSchool && customSchoolName.trimmingCharacters(in: .whitespaces).count >= 2)
        return nameOK && schoolOK
    }

    private func prefill() {
        if let details = account.profileDetails {
            firstName = details.firstName ?? ""
            schoolYear = details.schoolYear
            if let id = details.schoolID, let school = MedicalSchoolDatabase.school(withID: id) {
                selectedSchool = school
            } else if let name = details.schoolName, !name.isEmpty {
                isCustomSchool = true
                customSchoolName = name
            }
        }
        if let existing = account.accountEmail { email = existing }
    }

    private func fail(_ message: String) {
        withAnimation { errorMessage = message }
        shakeTrigger += 1
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    // MARK: - Actions

    private func sendCode() async {
        guard !isSending else { return }
        isSending = true
        errorMessage = nil
        defer { isSending = false }

        do {
            try await account.sendEmailCode(email)
            resendAvailableAt = Date().addingTimeInterval(30)
            AnalyticsManager.shared.track("account_gate_email_submitted", properties: [
                "is_school_email": AccountGate.isSchoolEmail(email),
                "cases_played": casesPlayed,
            ])
            if step != .code {
                withAnimation(.spring(duration: 0.45)) { step = .code }
            }
        } catch {
            let text = error.localizedDescription.lowercased()
            fail(text.contains("rate")
                 ? "Too many codes requested just now. Wait a minute and try again."
                 : "We couldn't send a code to that address. Check it and try again.")
            print("⚠️ gate sendEmailCode error: \(error.localizedDescription)")
        }
    }

    private func verifyCode() async {
        guard !isVerifying, code.count >= 6 else { return }
        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        let outcome = await account.verifyEmailCode(email, code: code)
        switch outcome {
        case .linked(let merged):
            mergedProgress = merged
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            account.trackAccountLinked(method: "email_gate")
            AnalyticsManager.shared.track("account_gate_code_verified", properties: [
                "merged_progress": merged,
                "is_school_email": AccountGate.isSchoolEmail(email),
            ])
            prefill()
            withAnimation(.spring(duration: 0.45)) {
                step = account.needsProfileDetails ? .aboutYou : .done
            }
        case .invalidCode, .error:
            code = ""
            fail(outcome.message)
        }
    }

    private func saveAboutYou() async {
        guard !isSaving, aboutYouIsValid else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        let schoolID: String
        let schoolName: String
        let source: AccountManager.SchoolSource
        if let school = selectedSchool {
            schoolID = school.id
            schoolName = school.name
            source = .picker
        } else {
            // Same shape as the web app's "not listed" ids.
            schoolID = "custom_" + UUID().uuidString.prefix(8).lowercased()
            schoolName = customSchoolName
            source = .custom
        }

        do {
            try await account.saveProfileDetails(firstName: firstName, schoolID: schoolID,
                                                 schoolName: schoolName, source: source,
                                                 schoolYear: schoolYear)
            AnalyticsManager.shared.track("account_gate_profile_saved", properties: [
                "school_source": source.rawValue,
                "has_school_year": schoolYear != nil,
            ])
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            focus = nil
            withAnimation(.spring(duration: 0.45)) { step = .done }
        } catch {
            fail("We couldn't save that. Check your connection and try again.")
            print("⚠️ saveProfileDetails error: \(error.localizedDescription)")
        }
    }
}

// MARK: - Building blocks

/// Soft lavender wash with two slow-drifting colour blobs, matching the home
/// screen and getrounds.app. Deep indigo in dark mode, so text that follows
/// the system colour scheme stays readable. Shared by the account gate and
/// onboarding.
struct GateBackground: View {
    @Environment(\.colorScheme) private var scheme
    @State private var drift = false

    var body: some View {
        ZStack {
            LinearGradient(colors: scheme == .dark
                           ? [Color(red: 0.06, green: 0.07, blue: 0.15), Color(red: 0.11, green: 0.07, blue: 0.19)]
                           : [Color(red: 0.93, green: 0.95, blue: 1.0), Color(red: 0.97, green: 0.93, blue: 1.0)],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(Color.blue.opacity(scheme == .dark ? 0.28 : 0.18)).frame(width: 320).blur(radius: 70)
                .offset(x: drift ? -120 : -80, y: drift ? -300 : -260)
            Circle().fill(Color.purple.opacity(scheme == .dark ? 0.26 : 0.16)).frame(width: 300).blur(radius: 70)
                .offset(x: drift ? 140 : 100, y: drift ? 320 : 280)
        }
        // Scoped to `drift`: a `withAnimation` here would also catch the
        // screen's own first layout (in a sheet, the scroll content then
        // drifts forever and its buttons stop taking taps).
        .animation(.easeInOut(duration: 6).repeatForever(autoreverses: true), value: drift)
        .ignoresSafeArea()
        .onAppear { drift = true }
    }
}

private struct GateHero: View {
    let symbol: String
    let colors: [Color]
    var wave = false
    @State private var animate = false

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: colors.map { $0.opacity(0.18) },
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 104, height: 104)
                .scaleEffect(animate ? 1.06 : 0.96)
            Image(systemName: symbol)
                .font(.system(size: 46, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .rotationEffect(.degrees(wave && animate ? 14 : 0), anchor: .bottomTrailing)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: wave ? 0.5 : 1.6).repeatForever(autoreverses: true)) {
                animate = true
            }
        }
        .accessibilityHidden(true)
    }
}

private struct GateTextField: View {
    let icon: String
    let placeholder: String
    @Binding var text: String
    let isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(isFocused ? Color.accentColor : .secondary)
                .frame(width: 20)
            TextField(placeholder, text: $text)
                .font(.body)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isFocused ? Color.accentColor : Color(.separator), lineWidth: isFocused ? 2 : 1)
        )
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

struct GatePrimaryButton: View {
    let title: String
    let busyTitle: String
    let isBusy: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isBusy { ProgressView().tint(.white) }
                Text(isBusy ? busyTitle : title)
                    .font(.system(.headline, design: .rounded).weight(.bold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .foregroundStyle(.white)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isEnabled && !isBusy
                          ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                          : AnyShapeStyle(Color.gray.opacity(0.35)))
            )
            .shadow(color: isEnabled ? Color.purple.opacity(0.3) : .clear, radius: 12, y: 6)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!isEnabled || isBusy)
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}

struct StepDots: View {
    let current: Int
    let total: Int
    let offset: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<total, id: \.self) { i in
                let active = i + offset == current
                Capsule()
                    .fill(i + offset <= current
                          ? AnyShapeStyle(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                          : AnyShapeStyle(Color.gray.opacity(0.25)))
                    .frame(width: active ? 24 : 8, height: 8)
            }
        }
        .animation(.spring(duration: 0.35), value: current)
        .accessibilityLabel("Step \(current - offset + 1) of \(total)")
    }
}

/// Eight boxes over one invisible field, so paste and iOS's "From Messages /
/// Mail" code suggestion both work.
private struct CodeBoxes: View {
    @Binding var code: String
    let length: Int
    let isFocused: Bool

    var body: some View {
        ZStack {
            TextField("", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .foregroundStyle(.clear)
                .tint(.clear)
                .accessibilityLabel("Verification code")

            HStack(spacing: 6) {
                ForEach(0..<length, id: \.self) { i in
                    let chars = Array(code)
                    let filled = i < chars.count
                    let isCursor = isFocused && i == chars.count
                    Text(filled ? String(chars[i]) : "")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(isCursor ? Color.accentColor : (filled ? Color.purple.opacity(0.5) : Color(.separator)),
                                        lineWidth: isCursor ? 2 : 1)
                        )
                        .scaleEffect(filled ? 1 : 0.97)
                        .animation(.spring(duration: 0.2), value: filled)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// A big check with a ring of emoji that bursts outward once.
private struct ConfettiCheck: View {
    @State private var burst = false
    private let pieces = ["🎉", "🔥", "🩺", "⭐️", "🎓", "💜", "✨", "🧠"]

    var body: some View {
        ZStack {
            ForEach(pieces.indices, id: \.self) { i in
                let angle = Double(i) / Double(pieces.count) * 2 * .pi
                Text(pieces[i])
                    .font(.title)
                    .offset(x: burst ? cos(angle) * 110 : 0, y: burst ? sin(angle) * 110 : 0)
                    .opacity(burst ? 1 : 0)
                    .scaleEffect(burst ? 1 : 0.2)
            }
            Circle()
                .fill(LinearGradient(colors: [.green, .mint], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 110, height: 110)
                .shadow(color: .green.opacity(0.35), radius: 16, y: 8)
                .scaleEffect(burst ? 1 : 0.4)
            Image(systemName: "checkmark")
                .font(.system(size: 52, weight: .bold))
                .foregroundStyle(.white)
                .scaleEffect(burst ? 1 : 0.2)
        }
        .frame(height: 240)
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.55)) { burst = true }
        }
        .accessibilityHidden(true)
    }
}

private struct Shake: GeometryEffect {
    var trigger: Int
    var animatableData: CGFloat

    init(trigger: Int) {
        self.trigger = trigger
        self.animatableData = CGFloat(trigger)
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(animatableData * .pi * 4), y: 0))
    }
}
