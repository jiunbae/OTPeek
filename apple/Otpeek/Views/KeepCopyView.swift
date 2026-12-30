import SwiftUI
import UniformTypeIdentifiers

/// How to get the codes back when this device is gone: a copy of them outside it, and what opens the copy.
struct KeepCopyView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var appLock: AppLock
    @Environment(\.dismiss) private var dismiss

    @State private var copy: BackupDocument?
    @State private var saving = false
    @State private var saved = false
    @State private var problem: String?
    @State private var password = ""
    @State private var confirmation = ""
    private enum Field { case password, confirmation }
    @FocusState private var focus: Field?

    /// The password that was made a moment ago, so that it need not be typed again.
    private var knownPassword: String? { appState.passwordForCopy }
    private var newPassword: NewPassword { NewPassword(password: password, confirmation: confirmation) }
    private var canSave: Bool { knownPassword != nil || newPassword.problem == nil }

    #if os(iOS)
    private let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    #else
    private let device = "Mac"
    #endif

    var body: some View {
        NavigationStack {
            ScrollViewReader { page in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("If you lose this \(device)")
                                .font(.title2.bold())
                                .accessibilityAddTraits(.isHeader)
                            Text("Keep a copy of your codes somewhere else. With it, a new \(device) has them back in a minute.")
                                .foregroundStyle(.secondary)
                        }
                        part(done: saved, number: 1, title: saved ? "Copy saved" : "Save a copy",
                             text: "A locked file with all your codes. Choose a place that is not only on this \(device), like iCloud Drive. Nobody can read it without the password.")
                        passwordPart.id(Field.password)
                        part(done: false, number: 3, title: "On a new \(device)",
                             text: "Install OTPeek, tap Restore from Backup, and choose the file.")
                        if let problem {
                            Text(problem).font(.callout).foregroundStyle(.red)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(24)
                    .frame(maxWidth: 520, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                #if os(iOS)
                // Both fields fit between the keyboard and the top only when the page is moved up to them.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    if focus != nil { withAnimation { page.scrollTo(Field.password, anchor: .top) } }
                }
                #endif
            }
            .safeAreaInset(edge: .bottom) { button }
            .toolbar {
                if !saved { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
            }
        }
        .fileExporter(isPresented: $saving, document: copy, contentType: BackupDocument.type,
                      defaultFilename: "OTPeek Codes") { result in
            copy = nil
            switch result {
            case .success:
                appState.copyWasSaved()
                saved = true
                problem = nil
            case .failure(let error):
                problem = "The copy could not be saved: \(error.localizedDescription)"
            }
        }
        .onReceive(appLock.$isLocked) { locked in
            if locked { password = ""; confirmation = ""; appState.passwordForCopy = nil }
        }
        .onDisappear { appState.passwordForCopy = nil }
        #if os(macOS)
        .frame(width: 460, height: 520)
        #endif
    }

    private func part(done: Bool, number: Int, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if done { Image(systemName: "checkmark").accessibilityLabel("Done") } else { Text("\(number)") }
            }
            .font(.subheadline.bold())
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Circle().fill(done ? Color.green : Color.accentColor))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var passwordPart: some View {
        VStack(alignment: .leading, spacing: 12) {
            if knownPassword != nil {
                part(done: false, number: 2, title: "Remember your password",
                     text: "The one you just made opens the copy. If you forget it, OTPeek still opens on this \(device), and you can save a new copy with a new password.")
            } else {
                part(done: false, number: 2, title: "Choose a password for it",
                     text: "It opens the copy. If you forget it, save a new copy with a new password.")
                if !saved {
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField("Password", text: $password)
                            .focused($focus, equals: .password)
                            .submitLabel(.next)
                            .onSubmit { focus = .confirmation }
                        if let text = newPassword.lengthProblem { FieldReason(text: text, isError: false) }
                        SecureField("Confirm Password", text: $confirmation)
                            .focused($focus, equals: .confirmation)
                            .submitLabel(.done)
                        if let text = newPassword.confirmationProblem { FieldReason(text: text, isError: newPassword.isMismatch) }
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.leading, 40)
                }
            }
        }
    }

    private var button: some View {
        Button {
            if saved { dismiss() } else { save() }
        } label: {
            Label(saved ? "Done" : "Save a Copy", systemImage: saved ? "checkmark" : "square.and.arrow.down").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!saved && !canSave)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func save() {
        guard let data = appState.exportBackup(password: knownPassword ?? password) else {
            problem = appState.lastError ?? "The copy could not be made."
            appState.lastError = nil
            return
        }
        copy = BackupDocument(data: data)
        saving = true
    }
}

/// An encrypted backup on its way to a file.
struct BackupDocument: FileDocument {
    static let type = UTType("com.otpeek.otpvault") ?? .data
    static let readableContentTypes: [UTType] = [type]
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Says above the codes that they exist nowhere else.
struct OnlyHereCard: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        Button { appState.showingKeepCopy = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "lifepreserver").font(.title3).foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(appState.keepsNothingElsewhere ? "Your codes are only on this device" : "Some codes are only on this device")
                        .font(.subheadline.weight(.semibold))
                    Text("Keep a copy in case you lose it").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
