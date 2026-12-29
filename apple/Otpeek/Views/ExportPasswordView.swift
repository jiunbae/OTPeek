import SwiftUI

/// Asks for the password of a new backup, twice, and says why it cannot be used yet.
/// A typo here would make a backup that nobody can open.
struct ExportPasswordView: View {
    @Environment(\.dismiss) private var dismiss
    let appLock: AppLock
    let onExport: (String) -> Void

    @State private var password = ""
    @State private var confirmation = ""
    @State private var isClosing = false
    @FocusState private var isPasswordFocused: Bool

    /// Unlike the master password, a backup password has no minimum length.
    private var isMismatch: Bool { !password.hasPrefix(confirmation) }
    private var passwordProblem: String? { password.isEmpty && !isClosing ? "Enter a password." : nil }
    private var confirmationProblem: String? {
        if isMismatch { return "The passwords don’t match." }
        return confirmation == password ? nil : "Enter the password again."
    }
    private var problem: String? { passwordProblem ?? confirmationProblem }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                        .focused($isPasswordFocused)
                        .accessibilityHint(passwordProblem ?? "")
                    if let passwordProblem { FieldReason(text: passwordProblem, isError: false) }
                    SecureField("Confirm Password", text: $confirmation)
                        .onSubmit(export)
                        .accessibilityHint(confirmationProblem ?? "")
                    if let confirmationProblem { FieldReason(text: confirmationProblem, isError: isMismatch) }
                } footer: {
                    Text("Choose a password to encrypt the backup file and enter it twice. It is needed to restore and cannot be recovered.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Backup Password")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export", action: export)
                        .disabled(problem != nil)
                        .accessibilityHint(problem ?? "")
                }
            }
        }
        .onAppear { isPasswordFocused = true }
        #if os(iOS)
        // Swiping the form away would skip `close()`.
        .interactiveDismissDisabled(!password.isEmpty || !confirmation.isEmpty)
        #endif
        // The lock screen takes the form away without `close()`. This runs just before that.
        .onReceive(appLock.$isLocked) { locked in
            if locked { clear() }
        }
        // VoiceOver stays on the field while typing and would not notice the text below it.
        .task(id: isMismatch) {
            guard isMismatch else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if let confirmationProblem { AccessibilityNotification.Announcement(confirmationProblem).post() }
        }
        #if os(macOS)
        .frame(width: 400, height: 260)
        #endif
    }

    private func export() {
        guard problem == nil, !isClosing else { return }
        onExport(password)
        close()
    }

    /// Empties the fields first, so that no filled password field is there when the form goes away.
    /// iOS 27 did not offer to save this password either way.
    private func close() {
        isClosing = true
        clear()
        dismiss()
    }

    private func clear() {
        password = ""
        confirmation = ""
    }
}
