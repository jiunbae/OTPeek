import SwiftUI

struct AddAccountView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var issuer = ""
    @State private var accountName = ""
    @State private var secretKey = ""
    @State private var otpType: OtpType = .totp
    @State private var algorithm: HashAlgorithm = .sha1
    @State private var digits = 6
    @State private var period = 30
    @State private var showingError = false
    @State private var errorMessage = ""
    /// Typing paused on an incomplete secret, and it has stayed incomplete since.
    @State private var showsIncomplete = false
    @State private var announcedProblem: ManualEntry.SecretProblem?
    @State private var isClosing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Website or app (e.g., Google)", text: $issuer)
                    TextField("Your email or user name there", text: $accountName)
                        .accessibilityHint(entry.nameProblem ?? "")
                    if let problem = entry.nameProblem {
                        FieldReason(text: problem, isError: false)
                    }
                    SecureField("Setup key", text: $secretKey)
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityHint(shownSecretProblem?.message ?? "")
                    if let problem = shownSecretProblem {
                        FieldReason(text: problem.message, isError: problem == .wrongCharacters)
                    }
                } header: {
                    Text("Copy These from the Website")
                } footer: {
                    Text("The setup key is the long line of letters and numbers next to the QR code. Many websites show it after “Can’t scan it?” or “Enter a key instead”.")
                }

                Section {
                    DisclosureGroup("Advanced") {
                        Text("Leave these as they are unless the website tells you otherwise.")
                            .font(.footnote).foregroundStyle(.secondary)
                        advancedOptions
                    }
                }

                // Before there is a vault the key is not saved yet, so its code must not be used.
                if appState.isReady {
                    Section {
                        HStack {
                            Spacer()

                            if !secretKey.isEmpty {
                                VStack(spacing: 8) {
                                    Text(previewCode)
                                        .font(.system(.largeTitle, design: .monospaced))
                                        .fontWeight(.bold)

                                    if previewCode.contains(where: \.isNumber) {
                                        Text("Type this code into the website")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            } else {
                                Text("Your code appears here")
                                    .foregroundColor(.secondary)
                            }

                            Spacer()
                        }
                        .padding(.vertical, 8)
                    } header: {
                        Text("Code")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Account")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        close()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        addAccount()
                    }
                    .disabled(entry.problem != nil)
                    .accessibilityHint(entry.problem ?? "")
                }
            }
            #if os(iOS)
            // Swiping the form away would skip `close()`.
            .interactiveDismissDisabled(!secretKey.isEmpty)
            #endif
            // The lock screen takes the form away without `close()`. This runs just before that;
            // `onDisappear` is too late.
            .onReceive(appState.appLock.$isLocked) { locked in
                if locked { secretKey = "" }
            }
            .task(id: secretKey) { await secretChanged() }
            .alert("Error", isPresented: $showingError) {
                Button("OK") {}
            } message: {
                Text(errorMessage)
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 500)
        #endif
    }

    @ViewBuilder
    private var advancedOptions: some View {
        Picker("Type", selection: $otpType) {
            Text("TOTP (Time-based)").tag(OtpType.totp)
            Text("HOTP (Counter-based)").tag(OtpType.hotp)
        }

        Picker("Algorithm", selection: $algorithm) {
            Text("SHA1").tag(HashAlgorithm.sha1)
            Text("SHA256").tag(HashAlgorithm.sha256)
            Text("SHA512").tag(HashAlgorithm.sha512)
        }

        Picker("Digits", selection: $digits) {
            Text("6").tag(6)
            Text("7").tag(7)
            Text("8").tag(8)
        }

        if otpType == .totp {
            Picker("Period", selection: $period) {
                Text("30 seconds").tag(30)
                Text("60 seconds").tag(60)
            }
        }
    }

    private var entry: ManualEntry {
        ManualEntry(accountName: accountName, secretKey: secretKey)
    }

    /// A secret is incomplete at many points while it is typed, so that waits for a pause.
    private var shownSecretProblem: ManualEntry.SecretProblem? {
        let problem = entry.secretProblem
        return isClosing || (problem == .incomplete && !showsIncomplete) ? nil : problem
    }

    /// Runs again, cancelling the previous wait, whenever the secret changes.
    private func secretChanged() async {
        let problem = entry.secretProblem
        if problem != .incomplete { showsIncomplete = false }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        showsIncomplete = problem == .incomplete

        // VoiceOver stays on the field while typing and would not notice the text below it.
        guard problem != announcedProblem else { return }
        announcedProblem = problem
        if let problem, problem != .missing {
            AccessibilityNotification.Announcement(problem.message).post()
        }
    }

    private var previewCode: String {
        let account = OtpAccount(
            issuer: issuer,
            accountName: accountName,
            secretKey: entry.cleanedSecret,
            type: otpType,
            algorithm: algorithm,
            digits: digits,
            period: period
        )
        return account.generateCode() ?? "------"
    }

    private func addAccount() {
        if let problem = entry.problem {
            errorMessage = problem
            showingError = true
            return
        }

        let account = OtpAccount(
            issuer: issuer.trimmingCharacters(in: .whitespaces),
            accountName: accountName.trimmingCharacters(in: .whitespaces),
            secretKey: entry.cleanedSecret,
            type: otpType,
            algorithm: algorithm,
            digits: digits,
            period: period
        )

        if let message = appState.addAccount(account) {
            errorMessage = message
            showingError = true
        } else {
            close()
        }
    }

    /// iOS offers to save what a password field holds when its form goes away. The secret must
    /// not end up in the Passwords app, so empty the field first. A `textContentType` does not help.
    private func close() {
        isClosing = true
        secretKey = ""
        dismiss()
    }
}

/// The line below a field that says what it still needs.
struct FieldReason: View {
    let text: String
    let isError: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if isError {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
            Text(text)
                .foregroundStyle(isError ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .listRowSeparator(.hidden, edges: .top)
    }
}

// MARK: - Preview

#Preview {
    AddAccountView()
        .environmentObject(AppState())
}
