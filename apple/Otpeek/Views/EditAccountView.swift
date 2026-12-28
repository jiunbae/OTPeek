import SwiftUI

struct EditAccountView: View {
    let account: OtpAccount
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var issuer: String
    @State private var accountName: String
    @State private var isFavorite: Bool
    @State private var color: String
    @State private var saveError: String?
    /// The account as it was when the sheet opened; `account` follows later syncs.
    @State private var original: OtpAccount

    private let colors = [
        "#512BD4", "#E91E63", "#2196F3", "#4CAF50",
        "#FF9800", "#9C27B0", "#00BCD4", "#795548"
    ]

    init(account: OtpAccount) {
        self.account = account
        _original = State(initialValue: account)
        _issuer = State(initialValue: account.issuerText)
        _accountName = State(initialValue: account.accountName)
        _isFavorite = State(initialValue: account.isFavorite)
        _color = State(initialValue: account.displayColor)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Account Information") {
                    TextField("Issuer", text: $issuer)
                    TextField("Account Name", text: $accountName)
                        .accessibilityHint(nameProblem ?? "")
                    if let nameProblem {
                        FieldReason(text: nameProblem, isError: false)
                    }
                }

                Section("Options") {
                    Toggle("Favorite", isOn: $isFavorite)

                    HStack {
                        Text("Color")
                        Spacer()
                        ColorSwatches(colors: colors, size: 24, selection: $color)
                    }
                }

                Section("Details") {
                    LabeledContent("Type", value: account.type.rawValue)
                    LabeledContent("Algorithm", value: account.algorithm.rawValue)
                    LabeledContent("Digits", value: "\(account.digits)")
                    if account.type == .totp {
                        LabeledContent("Period", value: "\(account.period) seconds")
                    }
                }
            }
            .formStyle(.grouped)
            .saveErrorAlert($saveError)
            .task(id: nameProblem) { await announceNameProblem() }
            .navigationTitle("Edit Account")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveChanges()
                    }
                    .disabled(nameProblem != nil)
                    .accessibilityHint(nameProblem ?? "")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 400)
        #endif
    }

    private var nameProblem: String? { ManualEntry.nameProblem(accountName) }

    /// VoiceOver stays on the field while typing and would not notice the text below it.
    /// Waits for a pause, because clearing the name is often the first step of replacing it.
    private func announceNameProblem() async {
        guard let nameProblem else { return }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        AccessibilityNotification.Announcement(nameProblem).post()
    }

    private func saveChanges() {
        // A sync may have changed the account while this sheet was open, so write only the
        // fields the user changed.
        var updated = appState.accounts.first { $0.id == account.id } ?? account
        if issuer != original.issuerText {
            let trimmedIssuer = issuer.trimmingCharacters(in: .whitespaces)
            updated.issuer = trimmedIssuer.isEmpty ? nil : trimmedIssuer
        }
        if accountName != original.accountName {
            updated.accountName = accountName.trimmingCharacters(in: .whitespaces)
        }
        if isFavorite != original.isFavorite { updated.isFavorite = isFavorite }
        if color != original.displayColor { updated.color = color }

        saveError = appState.saveAccount(updated)
        if saveError == nil { dismiss() }
    }
}

/// A row of color buttons with names for VoiceOver.
struct ColorSwatches: View {
    let colors: [String]
    let size: CGFloat
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(colors, id: \.self) { hex in
                Button { selection = hex } label: {
                    Circle()
                        .fill(Color(hex: hex) ?? .blue)
                        .frame(width: size, height: size)
                        .overlay(Circle().stroke(Color.primary, lineWidth: selection == hex ? 2 : 0))
                        #if os(iOS)
                        .frame(width: size + 8, height: 44)
                        #else
                        .frame(width: size + 8, height: size + 8)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.names[hex] ?? hex)
                .accessibilityAddTraits(selection == hex ? .isSelected : [])
            }
        }
    }

    private static let names = [
        "#512BD4": "Violet", "#E91E63": "Pink", "#2196F3": "Blue", "#4CAF50": "Green",
        "#FF9800": "Orange", "#9C27B0": "Purple", "#00BCD4": "Cyan", "#795548": "Brown",
        "#007AFF": "Blue", "#34C759": "Green", "#FF9500": "Orange", "#FF3B30": "Red",
        "#5856D6": "Indigo", "#FF2D55": "Pink", "#00C7BE": "Teal", "#AF52DE": "Purple"
    ]
}

extension View {
    /// Keeps an editor open when saving failed, so the input is not lost.
    func saveErrorAlert(_ message: Binding<String?>) -> some View {
        alert("Not Saved", isPresented: Binding(get: { message.wrappedValue != nil },
                                                set: { if !$0 { message.wrappedValue = nil } }),
              presenting: message.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
    }

    /// For sheets the main window does not open itself: its alerts wait until they close.
    func holdsMainAlerts(_ store: AppState) -> some View {
        modifier(HoldsMainAlerts(store: store))
    }
}

private struct HoldsMainAlerts: ViewModifier {
    let store: AppState
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { store.openSheets.insert(id) }
            .onDisappear { store.openSheets.remove(id) }
    }
}

// MARK: - Preview

#Preview {
    EditAccountView(
        account: OtpAccount(
            issuer: "Google",
            accountName: "user@gmail.com",
            secretKey: "JBSWY3DPEHPK3PXP"
        )
    )
    .environmentObject(AppState())
}
