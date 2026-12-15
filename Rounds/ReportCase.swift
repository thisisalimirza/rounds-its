//
//  ReportCase.swift
//  Rounds
//
//  "Report a problem" from a case, into the same support inbox as the web.
//  It posts to getrounds.app/api/support (rounds-web app/api/support/route.ts)
//  with the web form's kinds and fields (app/support/SupportForm.tsx):
//
//    kind     "content" (This answer is wrong), "bug" or "refund"
//    body     8 to 2000 characters
//    email    optional, for a reply
//    caseId   this case, so a content report reaches its author and reviewer
//    company  the honeypot field; always empty from the app
//
//  Mail is the fallback when the inbox can't be reached (offline, or the
//  server is down), so a report is never lost.
//

import SwiftUI

// MARK: - Client

enum SupportReport {
    enum Kind: String, CaseIterable, Identifiable {
        case content, bug, refund
        var id: String { rawValue }
        /// The web form's labels.
        var label: String {
            switch self {
            case .content: return "This answer is wrong"
            case .bug: return "Something is broken"
            case .refund: return "Refund request"
            }
        }
    }

    enum Outcome: Equatable {
        case saved
        /// The server read it and said no (too short, too many from this
        /// network). Its words are shown as they are.
        case rejected(String)
        /// Couldn't reach the inbox: offer Mail instead.
        case unreachable
    }

    static let minLength = 8
    static let maxLength = 2000
    static var endpoint: URL { URL(string: "\(AppLinks.website)/api/support")! }

    private struct Payload: Encodable {
        let kind: String
        let body: String
        let email: String
        let caseId: String
        let company: String
    }

    private struct Reply: Decodable { let ok: Bool?; let error: String? }

    static func send(kind: Kind, body: String, email: String, caseID: UUID) async -> Outcome {
        #if DEBUG && targetEnvironment(simulator)
        // Debug builds talk to production. A report from the simulator would
        // land in the real inbox and notify the case's author, so it stops here.
        try? await Task.sleep(for: .milliseconds(600))
        print("🧪 Support report not sent from the simulator: \(kind.rawValue), \(body.count) characters")
        return .saved
        #else
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(Payload(
            kind: kind.rawValue,
            body: String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength)),
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            caseId: caseID.uuidString.lowercased(),
            company: ""
        ))
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let reply = try? JSONDecoder().decode(Reply.self, from: data)
            if (200..<300).contains(status), reply?.ok == true { return .saved }
            // 503 is "Reports are not open yet": the inbox is down, so Mail.
            if status >= 500 || status == 0 { return .unreachable }
            return .rejected(reply?.error ?? "Could not send that.")
        } catch {
            return .unreachable
        }
        #endif
    }

    /// The old path, kept as the fallback.
    static func mailURL(kind: Kind, caseTitle: String, body: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = "support@braskgroup.com"
        parts.queryItems = [
            URLQueryItem(name: "subject", value: "Rounds - \(kind.label): \(caseTitle)"),
            URLQueryItem(name: "body", value: body),
        ]
        return parts.url
    }
}

// MARK: - Sheet

struct ReportCaseSheet: View {
    @Environment(\.dismiss) private var dismiss
    let caseID: UUID
    let caseTitle: String

    @State private var kind: SupportReport.Kind = .content
    @State private var message = ""
    @State private var email = AccountManager.shared.accountEmail ?? ""
    @State private var sending = false
    @State private var outcome: SupportReport.Outcome?
    @FocusState private var focused: Bool

    private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { trimmed.count >= SupportReport.minLength && !sending }

    var body: some View {
        NavigationStack {
            Group {
                if outcome == .saved {
                    savedView
                } else {
                    form
                }
            }
            .navigationTitle("Report a problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if outcome == .saved {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if sending {
                            ProgressView()
                        } else {
                            Button("Send") { send() }
                                .fontWeight(.semibold)
                                .disabled(!canSend)
                                .accessibilityIdentifier("report.send")
                        }
                    }
                }
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                Picker("What is it", selection: $kind) {
                    ForEach(SupportReport.Kind.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("This case is attached to the report.")
            }

            Section {
                TextEditor(text: $message)
                    .frame(minHeight: 120)
                    .focused($focused)
                    .accessibilityIdentifier("report.body")
            } header: {
                Text("What happened")
            } footer: {
                problemFooter
            }

            Section {
                TextField("Email (optional)", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                Text("Add your email if you'd like a reply.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { focused = true }
    }

    @ViewBuilder
    private var problemFooter: some View {
        switch outcome {
        case .rejected(let text):
            Text(text).foregroundStyle(.red)
        case .unreachable:
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn't reach Rounds just now.")
                if let url = SupportReport.mailURL(kind: kind, caseTitle: caseTitle, body: trimmed) {
                    Button("Send it by email instead") {
                        UIApplication.shared.open(url)
                        dismiss()
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
        default:
            if !trimmed.isEmpty && trimmed.count < SupportReport.minLength {
                Text("Add a few words about what happened.")
            }
        }
    }

    private var savedView: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
            Text("Thanks, it's saved")
                .font(.system(.title3, design: .rounded).weight(.bold))
            Text(email.contains("@")
                 ? "A person on the team will read it and can reply to that address."
                 : "A person on the team will read it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func send() {
        guard canSend else { return }
        sending = true
        outcome = nil
        let kind = kind, body = trimmed, email = email, caseID = caseID
        Task {
            let result = await SupportReport.send(kind: kind, body: body, email: email, caseID: caseID)
            sending = false
            withAnimation { outcome = result }
            if result == .saved {
                AnalyticsManager.shared.track("case_reported", properties: [
                    "case_id": caseID.uuidString, "kind": kind.rawValue, "platform": "ios",
                ])
            }
        }
    }
}

#Preview {
    ReportCaseSheet(caseID: UUID(), caseTitle: "Pancreatic adenocarcinoma")
}
