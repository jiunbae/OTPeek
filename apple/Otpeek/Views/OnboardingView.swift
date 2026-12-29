import SwiftUI
import UniformTypeIdentifiers

/// 첫 실행 / 잠금 해제 / 복원 흐름. 데이터 계층이 코어로 바뀌면서 마스터 비밀번호로
/// 볼트를 생성/열기 하는 진입점이 필요해졌다.
struct OnboardingView: View {
    @EnvironmentObject var store: OtpStore
    @EnvironmentObject var incoming: IncomingVaultFile

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var showingRestore = false
    @State private var showingWebDAV = false
    @State private var restorePassword = ""
    @State private var restoreData: Data?
    @State private var restoreFileProblem: String?
    @State private var showingRestoreImporter = false
    @State private var confirmingEmptyVault = false
    @State private var confirmingRestore = false
    @State private var restoringFromWebDAV = false

    private enum Mode {
        case unlock      // 볼트 있음, VMK 없음
        case migrate     // 볼트 없음, 레거시 데이터 있음
        case create      // 신규 생성
    }

    private var mode: Mode {
        if store.vaultExists { return .unlock }
        if store.hasLegacyData { return .migrate }
        return .create
    }

    private var newPassword: NewPassword {
        NewPassword(password: password, confirmation: confirmPassword)
    }

    /// Why the main button cannot be used. Unlocking needs no explanation.
    private var problem: String? { mode == .unlock ? nil : newPassword.problem }

    // The Mac window does not scroll, so its text has to fit a small display above the Dock.
    #if os(macOS)
    private let spacing: CGFloat = 14
    private let margin: CGFloat = 24
    #else
    private let spacing: CGFloat = 24
    private let margin: CGFloat = 40
    #endif

    private var form: some View {
        VStack(spacing: spacing) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56))
                .foregroundColor(.accentColor)

            Text(title)
                .font(.title)
                .fontWeight(.bold)

            Text(subtitle)
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            if mode != .unlock { passwordFacts }

            VStack(alignment: .leading, spacing: 12) {
                SecureField(mode == .unlock ? "Master Password" : "Create Master Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityHint(mode == .unlock ? "" : newPassword.lengthProblem ?? "")

                if mode != .unlock {
                    if let problem = newPassword.lengthProblem {
                        FieldReason(text: problem, isError: false)
                    }
                    SecureField("Confirm Password", text: $confirmPassword)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityHint(newPassword.confirmationProblem ?? "")
                    if let problem = newPassword.confirmationProblem {
                        FieldReason(text: problem, isError: newPassword.isMismatch)
                    }
                }
            }
            .frame(maxWidth: 320)

            if store.isSyncing {
                ProgressView(store.lastSyncStatus)
            }

            if let error = store.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
            }

            Button(action: submit) {
                Text(primaryButtonTitle)
                    .frame(maxWidth: 320)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!isValid || store.isSyncing)
            .accessibilityHint(problem ?? "")

            if mode == .migrate {
                Button("Create Empty Vault…") {
                    confirmingEmptyVault = true
                }
                .disabled(!isValid || store.isSyncing)
            }

            if mode != .unlock {
                Button("Restore from Backup / iCloud") {
                    startRestore(webDAV: false)
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
                .disabled(store.isSyncing)
                Button("Restore from WebDAV") { startRestore(webDAV: true) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .disabled(store.isSyncing)
            }
        }
        .padding(margin)
    }

    /// When the password is needed, and what happens if it is forgotten, before it is chosen.
    /// The key that opens the vault stays in this device's Keychain, so the app opens without it.
    private var passwordFacts: some View {
        VStack(alignment: .leading, spacing: 12) {
            fact("checkmark.circle", "You won’t type it every day. OTPeek opens without it on this device.")
            fact("arrow.triangle.2.circlepath", "You need it to sync with another device or move to a new one.")
            fact("key", "Nobody can reset it for you. If you forget it, your codes still open on this device, and you can export a backup with a new password in Settings.")
        }
        .frame(maxWidth: 320, alignment: .leading)
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var screen: some View {
        #if os(macOS)
        // As tall as its text needs, so that a message below the fields is never cut off.
        form
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 460)
            .frame(minHeight: mode == .migrate ? 580 : 540)
        #else
        // Scrolls only when the keyboard or a large text size leaves too little room.
        GeometryReader { area in
            ScrollView {
                form.frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        #endif
    }

    var body: some View {
        screen
        // VoiceOver stays on the field while typing and would not notice the text below it.
        .task(id: newPassword.isMismatch) {
            guard mode != .unlock, newPassword.isMismatch else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if let message = newPassword.confirmationProblem {
                AccessibilityNotification.Announcement(message).post()
            }
        }
        .confirmationDialog("Create an empty vault?", isPresented: $confirmingEmptyVault, titleVisibility: .visible) {
            Button("Create Empty Vault", role: .destructive) {
                guard mode == .migrate, isValid, !store.isSyncing else { return }
                store.lastError = nil
                store.createVault(password: password)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Accounts from the earlier version will be kept on this device and left out of the new vault.")
        }
        .confirmationDialog("Restore without the earlier accounts?", isPresented: $confirmingRestore, titleVisibility: .visible) {
            Button("Restore Without Them", role: .destructive) { presentRestore() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Accounts from the earlier version are left out, and OTPeek does not offer to import them again. To keep them, choose Create & Migrate first, then merge the backup or join WebDAV in Settings.")
        }
        .sheet(isPresented: $showingRestore) { restoreSheet }
        .sheet(isPresented: $showingWebDAV) {
            WebDAVConnectionView(joining: true) { configuration, password in
                store.restoreFromWebDAV(configuration, password: password)
            }
        }
        // 신규 설치 상태에서 .otpvault 파일이 열리면, 그 파일을 복원 blob 으로 삼아 복원 시트를 연다.
        .onAppear { consumeIncomingFileIfNeeded() }
        .onChange(of: incoming.pendingData) { _, _ in consumeIncomingFileIfNeeded() }
    }

    /// 볼트가 아직 없을 때(=복원 가능한 create/migrate 모드) 열린 파일을 복원 대상으로 소비한다.
    /// pendingData 를 즉시 비워 RootView 의 가져오기 시트와 이중 처리되지 않게 한다.
    private func consumeIncomingFileIfNeeded() {
        guard mode != .unlock, let data = incoming.pendingData else { return }
        restoreData = data
        restoreFileProblem = nil
        incoming.pendingData = nil
        startRestore(webDAV: false)
    }

    private func startRestore(webDAV: Bool) {
        restoringFromWebDAV = webDAV
        if mode == .migrate { confirmingRestore = true } else { presentRestore() }
    }

    private func presentRestore() {
        if restoringFromWebDAV { showingWebDAV = true } else { showingRestore = true }
    }

    // MARK: - Copy

    private var title: String {
        switch mode {
        case .unlock: return "Unlock Vault"
        case .migrate: return "Set Master Password"
        case .create: return "Welcome"
        }
    }

    private var subtitle: String {
        switch mode {
        case .unlock:
            return "Enter your master password to unlock your accounts on this device."
        case .migrate:
            if store.legacyCount == 0 {
                return "We found data from an earlier version. Create a master password to import it into an encrypted vault."
            }
            return "We found \(store.legacyCount) existing account(s). Create a master password to import them into your new encrypted vault."
        case .create:
            return "Create a master password to encrypt your accounts."
        }
    }

    private var primaryButtonTitle: String {
        switch mode {
        case .unlock: return "Unlock"
        case .migrate: return "Create & Migrate"
        case .create: return "Create Vault"
        }
    }

    private var isValid: Bool {
        switch mode {
        case .unlock:
            return password.count >= 4
        case .migrate, .create:
            return newPassword.problem == nil
        }
    }

    private func submit() {
        store.lastError = nil
        switch mode {
        case .unlock: store.unlock(password: password)
        case .migrate: store.createVaultAndMigrate(password: password)
        case .create: store.createVault(password: password)
        }
    }

    // MARK: - Restore

    private var restoreSheet: some View {
        VStack(spacing: 20) {
            Text("Restore Vault")
                .font(.title2).fontWeight(.semibold)

            Text("Restore from iCloud (if you enabled Sync on another device) with the master password you used there, or from a backup file with the password you chose when you exported it. That password becomes the master password on this device.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            SecureField("Master or Backup Password", text: $restorePassword)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 300)

            // iCloud 복원: 파일 없이 비밀번호만으로 원격 볼트를 가져와 VMK 를 공유한다.
            Button {
                store.restoreFromICloud(password: restorePassword)
                showingRestore = false
            } label: {
                Label("Restore from iCloud", systemImage: "icloud.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .disabled(restorePassword.isEmpty)

            Divider().frame(maxWidth: 300)

            // 파일(백업 .otpvault) 복원.
            Button {
                showingRestoreImporter = true
            } label: {
                Label(restoreData == nil ? "Choose Backup File…" : "File Selected ✓",
                      systemImage: "doc")
            }
            if let problem = restoreFileProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 16) {
                Button("Cancel") { showingRestore = false }
                Button("Restore from File") {
                    if let data = restoreData {
                        store.restore(blob: data, password: restorePassword)
                        showingRestore = false
                    }
                }
                .buttonStyle(.bordered)
                .disabled(restoreData == nil || restorePassword.isEmpty)
            }
        }
        .padding(32)
        #if os(macOS)
        .frame(width: 380, height: restoreFileProblem == nil ? 340 : 400)
        #endif
        .fileImporter(
            isPresented: $showingRestoreImporter,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            switch BackupFile.read(picked: result) {
            case .success(let data):
                restoreData = data
                restoreFileProblem = nil
            case .failure(let problem):
                restoreData = nil
                restoreFileProblem = problem.message
            case nil: break
            }
        }
    }
}

#Preview {
    OnboardingView()
        .environmentObject(OtpStore())
        .environmentObject(IncomingVaultFile.shared)
}
