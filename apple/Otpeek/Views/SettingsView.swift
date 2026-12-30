import SwiftUI
import WidgetKit
import UniformTypeIdentifiers
import CloudKit
import StoreKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct SettingsView: View {
    @EnvironmentObject var appState: OtpStore
    @EnvironmentObject var appLock: AppLock
    @EnvironmentObject var store: StoreManager
    @AppStorage("autoClipboard") private var autoClipboard = true
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @AppStorage("hideDockIconWhenNoWindows") private var hideDockIconWhenNoWindows = true
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage(shareCopiedCodesKey, store: UserDefaults.appGroup) private var shareCopiedCodes = false
    @AppStorage(hideWidgetCodesKey, store: UserDefaults.appGroup) private var hideWidgetCodes = false
    @AppStorage("showFavicons", store: UserDefaults.appGroup) private var showFavicons = true
    @AppStorage(AppLock.enabledKey) private var biometricLockEnabled = false
    @AppStorage(AppLock.timeoutKey) private var autoLockMinutes = 5
    @State private var showingWidgetSettings = false
    @State private var showingQRImport = false

    /// iCloud/CloudKit availability for this build+account. nil = still checking.
    @State private var iCloudAvailable: Bool?

    // 백업 비밀번호 입력용
    @State private var showingExportPassword = false
    @State private var showingImportPassword = false
    @State private var backupPassword = ""
    /// Set when a backup password was accepted, until the export starts.
    @State private var exportPassword: String?
    @State private var pendingImportData: Data?
    @State private var importPasswordMessage = "Enter the password used to encrypt this backup."
    @State private var backupFeedback: BackupFeedback?
    // iOS: 문서 선택기(.fileImporter) 표시 여부. macOS 는 NSOpenPanel 을 직접 띄운다.
    @State private var showingImportPicker = false
    // 기존 iCloud 볼트를 이 기기로 받아오기(로컬 교체). 볼트가 이미 있어도 쓸 수 있는 진입점.
    @State private var showingICloudRestore = false
    @State private var showingWebDAV = false
    @State private var showingKeepCopy = false
    @State private var joiningWebDAV = false
    @State private var icloudRestorePassword = ""

    // 내보내기 대상: 파일로 저장할지 / 공유 시트(AirDrop 등)로 보낼지.
    private enum ExportDestination { case save, share }
    @State private var exportDestination: ExportDestination = .save

    private struct BackupFeedback {
        let message: String
        let isError: Bool
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }

    var body: some View {
        content
            .task { await checkICloudAvailability() }
            .sheet(isPresented: $showingWidgetSettings) {
                WidgetSettingsView().environmentObject(appState).holdsMainAlerts(appState)
            }
            #if os(macOS)
            .sheet(isPresented: $showingQRImport) {
                QRImageImportView().environmentObject(appState).holdsMainAlerts(appState)
            }
            #endif
            .sheet(isPresented: $showingKeepCopy) {
                KeepCopyView().environmentObject(appState).environmentObject(appLock).holdsMainAlerts(appState)
            }
            // The save and share screens cannot open until this one has closed.
            .sheet(isPresented: $showingExportPassword, onDismiss: exportBackup) {
                ExportPasswordView(appLock: appLock) { exportPassword = $0 }.holdsMainAlerts(appState)
            }
            .alert("Backup Password", isPresented: $showingImportPassword) {
                SecureField("Password", text: $backupPassword)
                Button("Cancel", role: .cancel) {
                    pendingImportData = nil
                    backupPassword = ""
                    importPasswordMessage = "Enter the password used to encrypt this backup."
                }
                Button("Import") { importBackup() }
                    .disabled(backupPassword.isEmpty)
            } message: {
                Text(importPasswordMessage)
            }
            .alert("Restore from iCloud", isPresented: $showingICloudRestore) {
                SecureField("Master Password", text: $icloudRestorePassword)
                Button("Cancel", role: .cancel) { icloudRestorePassword = "" }
                Button("Restore") {
                    appState.restoreFromICloud(password: icloudRestorePassword, replacingLocalVault: true)
                    icloudRestorePassword = ""
                }
            } message: {
                Text("Downloads your iCloud vault to this device and replaces the local one, adopting the shared key so sync works across devices. Enter the master password from the device where you set up Sync. Accounts that exist only on this device will be replaced.")
            }
            #if os(iOS)
            .fileImporter(
                isPresented: $showingImportPicker,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                guard !appLock.isLocked, let picked = BackupFile.read(picked: result) else { return }
                switch picked {
                case .failure(let problem):
                    pendingImportData = nil
                    backupFeedback = BackupFeedback(message: problem.message, isError: true)
                    return
                case .success(let data):
                    pendingImportData = data
                }
                backupPassword = ""
                importPasswordMessage = "Enter the password used to encrypt this backup."
                // fileImporter 가 닫히는 같은 런루프에서 alert 를 올리면 SwiftUI 가
                // 표시를 삼켜 "다이얼로그가 안 뜨는" 문제가 생긴다. 파일 선택기가
                // 완전히 사라진 뒤 다음 사이클에 비밀번호 alert 를 띄운다.
                presentImportPasswordAfterDismiss()
            }
            #endif
    }

    // MARK: - Platform shell

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        TabView {
            Form { generalSection }.formStyle(.grouped)
                .tabItem { Label("General", systemImage: "gearshape") }
            Form { securitySection }.formStyle(.grouped)
                .tabItem { Label("Security", systemImage: "lock") }
            Form { lossSection; syncSection }.formStyle(.grouped)
                .tabItem { Label("Sync", systemImage: "icloud") }
            Form { backupSection }.formStyle(.grouped)
                .tabItem { Label("Backup", systemImage: "externaldrive") }
            Form { supportSection }.formStyle(.grouped)
                .tabItem { Label("Support", systemImage: "heart") }
            Form { aboutSection }.formStyle(.grouped)
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 500, height: 420)
        .scenePadding([.top, .horizontal])
        #else
        Form {
            generalSection
            securitySection
            lossSection
            syncSection
            backupSection
            supportSection
            aboutSection
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        #endif
    }

    // MARK: - Support (one-time support / links)

    @ViewBuilder
    private var supportSection: some View {
        Section {
            if store.hasSupported {
                Label("Thank you for supporting OTPeek! ☕️", systemImage: "heart.fill")
                    .foregroundColor(.pink)
            } else if !store.isSupportStatusLoaded {
                HStack {
                    ProgressView()
                    Text("Checking support status…")
                        .foregroundColor(.secondary)
                }
            } else {
                ForEach(store.tipProducts, id: \.id) { product in
                    Button {
                        Task { await store.purchase(product) }
                    } label: {
                        HStack {
                            settingLabel(tipTitle(for: product.id), tipIcon(for: product.id))
                            Spacer()
                            Text(product.displayPrice).foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isPurchasing)
                }
            }
        } header: {
            Text("Support OTPeek")
        } footer: {
            Text("OTPeek is free to use. Support is optional and never unlocks features.")
        }

        Section {
            Link(destination: URL(string: "https://jiun.dev/OTPeek/")!) {
                settingLabel("Website", "globe")
            }
            Link(destination: URL(string: "https://github.com/jiunbae/OTPeek")!) {
                settingLabel("Source Code on GitHub", "chevron.left.forwardslash.chevron.right")
            }
            Link(destination: URL(string: "https://github.com/jiunbae/OTPeek/issues")!) {
                settingLabel("Report an Issue", "ladybug")
            }
        } header: {
            Text("Links")
        }
    }

    private func tipTitle(for id: String) -> String {
        switch id {
        case StoreManager.tipIDs[0]: return "Espresso Tip"
        case StoreManager.tipIDs[1]: return "Latte Tip"
        default:                     return "Dessert Tip"
        }
    }

    private func tipIcon(for id: String) -> String {
        switch id {
        case StoreManager.tipIDs[0]: return "cup.and.saucer"
        case StoreManager.tipIDs[1]: return "mug"
        default:                     return "birthday.cake"
        }
    }

    // MARK: - Security

    @ViewBuilder
    private var securitySection: some View {
        Section {
            Toggle(isOn: $biometricLockEnabled) {
                settingLabel("Require Touch ID / Face ID", "faceid",
                             detail: "Lock the app; unlock with biometrics or your device password.")
            }
            .tint(.green)
            .onChange(of: biometricLockEnabled) { _, locked in
                // Someone who locks the app expects the codes to be out of sight everywhere.
                // The lock takes this view away, so the change of that switch is not seen below.
                if locked {
                    hideWidgetCodes = true
                    WidgetCenter.shared.reloadAllTimelines()
                }
                appLock.settingsChanged()
            }
            .disabled(!AppLock.biometryAvailable())

            if biometricLockEnabled {
                Picker(selection: $autoLockMinutes) {
                    Text("Immediately").tag(0)
                    Text("After 1 minute").tag(1)
                    Text("After 5 minutes").tag(5)
                    Text("After 15 minutes").tag(15)
                    Text("After 1 hour").tag(60)
                } label: {
                    settingLabel("Auto-lock", "clock")
                }

                Button { appLock.lockNow() } label: {
                    actionRow("Lock Now", "lock.fill")
                }
                .buttonStyle(.plain)
            }

            Toggle(isOn: $hideWidgetCodes) {
                settingLabel("Hide codes in widgets", "eye.slash",
                             detail: "Widgets show your accounts without codes. Tap one to open OTPeek.")
            }
            .tint(.green)
            .onChange(of: hideWidgetCodes) { _, _ in WidgetCenter.shared.reloadAllTimelines() }

            if !AppLock.biometryAvailable() {
                Label("No Touch ID / Face ID or device passcode is set up on this device.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("Security")
        } footer: {
            Text("Turning on the lock also hides the codes in widgets. You can show them again here. Your master password is separate and is needed for sync and new devices.")
        }
    }

    // MARK: - General

    @ViewBuilder
    private var generalSection: some View {
        Section {
            Toggle(isOn: $autoClipboard) {
                settingLabel("Copy code to clipboard on tap", "doc.on.doc",
                             detail: "Tapping a code also copies it.")
            }
            Toggle(isOn: $shareCopiedCodes) {
                settingLabel("Paste codes on your other Apple devices", "macbook.and.iphone",
                             detail: "When off, a copied code stays on this device. When on, it is also placed on the clipboard of your nearby Apple devices.")
            }
            Toggle(isOn: $showFavicons) {
                settingLabel("Show website icons", "globe",
                             detail: "Fetches service favicons (cached locally).")
            }
            #if os(macOS)
            Toggle(isOn: $showInMenuBar) {
                settingLabel("Show in menu bar", "menubar.arrow.up.rectangle")
            }
            Toggle(isOn: $hideDockIconWhenNoWindows) {
                settingLabel("Hide Dock icon when no windows are open", "dock.rectangle",
                             detail: "Keeps OTPeek menu-bar only after closing all app windows.")
            }
            .disabled(!showInMenuBar)
            Toggle(isOn: $launchAtLogin) {
                settingLabel("Launch at login", "power")
            }
            #endif
        } header: {
            Text("General")
        }

        Section {
            Button { showingWidgetSettings = true } label: {
                navRow("Widget Settings", "square.grid.2x2")
            }
            .buttonStyle(.plain)

            Button { WidgetCenter.shared.reloadAllTimelines() } label: {
                actionRow("Refresh All Widgets", "arrow.clockwise")
            }
            .buttonStyle(.plain)
        } header: {
            Text("Widgets")
        }
    }

    // MARK: - Sync

    @ViewBuilder
    private var syncSection: some View {
        Section {
            switch iCloudAvailable {
            case nil:
                HStack {
                    settingLabel("Sync with iCloud", "arrow.triangle.2.circlepath")
                    Spacer()
                    ProgressView().controlSize(.small)
                }

            case .some(true):
                Toggle(isOn: Binding(
                    get: { appState.iCloudSyncEnabled },
                    set: { appState.setICloudSync(enabled: $0) }
                )) {
                    settingLabel("Sync with iCloud", "arrow.triangle.2.circlepath",
                                 detail: "Encrypted vault syncs across your devices.")
                }
                .tint(.green)
                .disabled(appState.isSyncing)

                // 다른 기기에서 이미 iCloud 동기화를 켠 경우, 이 기기(로컬 볼트가 이미 있어도)로
                // 원격 볼트를 받아오는 진입점. 원격을 비밀번호로 열어 공유 키를 채택하므로
                // 이후 양방향 동기화가 성립한다.
                Button { showingICloudRestore = true } label: {
                    settingLabel("Restore from iCloud", "icloud.and.arrow.down",
                                 detail: "Pull the vault from another device and replace this one.")
                }
                .buttonStyle(.plain)
                .disabled(appState.isSyncing)


            case .some(false):
                Toggle(isOn: .constant(false)) {
                    settingLabel("Sync with iCloud", "arrow.triangle.2.circlepath")
                }
                .tint(.green)
                .disabled(true)

                Label {
                    Text("iCloud isn’t available right now. Check that you’re signed in to iCloud in your device’s settings.")
                } icon: {
                    Image(systemName: "exclamationmark.icloud").foregroundColor(.orange)
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Button {
                joiningWebDAV = false
                showingWebDAV = true
            } label: {
                settingLabel(appState.webDAVSyncEnabled ? "Edit WebDAV Connection" : "Connect WebDAV",
                             "network", detail: "Sync an encrypted vault with Windows or the CLI.")
            }
            .buttonStyle(.plain)
            .disabled(!appState.isReady || appState.isSyncing)

            Button {
                joiningWebDAV = true
                showingWebDAV = true
            } label: {
                settingLabel("Join Existing WebDAV Vault", "arrow.down.to.line",
                             detail: "Keep your local accounts and join a vault already on your server.")
            }
            .buttonStyle(.plain)
            .disabled(!appState.isReady || appState.isSyncing)

            if appState.hasWebDAVRecoveryBackup {
                Button("Export Pre-Join Recovery Copy…") {
                    do {
                        saveBackup(try appState.webDAVRecoveryBackup(), hasAllCodes: false)
                    } catch {
                        backupFeedback = BackupFeedback(message: userMessage(for: error), isError: true)
                    }
                }
                .disabled(appState.isSyncing)
            }

            if appState.webDAVSyncEnabled {
                Button("Disconnect WebDAV", role: .destructive) {
                    appState.disconnectWebDAV()
                }
                .disabled(appState.isSyncing)
            }

            if appState.iCloudSyncEnabled || appState.webDAVSyncEnabled {
                Toggle("Sync Automatically", isOn: Binding(
                    get: { appState.automaticSyncEnabled },
                    set: { appState.setAutomaticSync(enabled: $0) }
                ))

                Button { appState.syncNow() } label: {
                    HStack {
                        actionRow("Sync Now", "arrow.triangle.2.circlepath")
                        Spacer()
                        if appState.isSyncing { ProgressView().controlSize(.small) }
                    }
                }
                .buttonStyle(.plain)
                .disabled(appState.isSyncing)

            }

            if appState.iCloudSyncEnabled || appState.webDAVSyncEnabled
                || appState.lastSyncStatus != "Never synced" {
                LabeledContent("Status") {
                    Text(appState.lastSyncStatus)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                .font(.caption)
            }
        } header: {
            Text("Vault Sync")
        } footer: {
            Text("Choose one sync service for this vault. New devices can restore it from the same service.")
        }
        .sheet(isPresented: $showingWebDAV) {
            WebDAVConnectionView(joining: joiningWebDAV, keepsLocalVault: joiningWebDAV,
                                 savedConfiguration: appState.savedWebDAVConfiguration) { configuration, password in
                if joiningWebDAV {
                    appState.restoreFromWebDAV(configuration, password: password)
                } else {
                    appState.configureWebDAV(configuration)
                }
            }
            .holdsMainAlerts(appState)
        }
    }

    // MARK: - If this device is gone

    private var lossSection: some View {
        Section {
            Label {
                Text(lossStatus).fixedSize(horizontal: false, vertical: true)
            } icon: {
                if appState.hasCodesOnlyHere {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if isKeptElsewhere {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
            }
            Button { showingKeepCopy = true } label: { navRow("Save a Copy", "square.and.arrow.down") }
                .buttonStyle(.plain)
        } header: {
            Text("If You Lose This Device")
        } footer: {
            Text("On a new device, install OTPeek and tap Restore on the first screen.")
        }
    }

    private var isKeptElsewhere: Bool {
        !appState.accounts.isEmpty && !appState.hasCodesOnlyHere && (appState.isSynced || appState.copySavedAt != nil)
    }

    private var lossStatus: String {
        if appState.accounts.isEmpty { return "No codes yet." }
        if appState.keepsNothingElsewhere { return "Your codes are only on this device." }
        if appState.hasCodesOnlyHere { return "Some codes are only on this device." }
        if appState.isSynced { return appState.webDAVSyncEnabled ? "Your codes are also on your WebDAV server." : "Your codes are also in iCloud." }
        guard let date = appState.copySavedAt else { return "Keep a copy of your codes outside this device." }
        return "You saved a copy on \(date.formatted(date: .abbreviated, time: .omitted))."
    }

    // MARK: - Backup

    @ViewBuilder
    private var backupSection: some View {
        if let feedback = backupFeedback {
            Section {
                Label(feedback.message,
                      systemImage: feedback.isError
                          ? "exclamationmark.triangle.fill"
                          : "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(feedback.isError ? Color.red : Color.green)
                    .textSelection(.enabled)
            }
        }

        Section {
            #if os(macOS)
            Button { showingQRImport = true } label: {
                actionRow("Import from QR Image", "qrcode.viewfinder")
            }
            .buttonStyle(.plain)
            #endif

            Button { pickImportFile() } label: {
                actionRow("Import Backup File", "square.and.arrow.down")
            }
            .buttonStyle(.plain)
        } header: {
            Text("Import")
        }

        Section {
            Button {
                exportDestination = .save
                exportPassword = nil
                backupFeedback = nil
                showingExportPassword = true
            } label: {
                actionRow("Export Encrypted Backup", "square.and.arrow.up")
            }
            .buttonStyle(.plain)

            Button {
                exportDestination = .share
                exportPassword = nil
                backupFeedback = nil
                showingExportPassword = true
            } label: {
                actionRow("Share Backup (AirDrop…)", "paperplane")
            }
            .buttonStyle(.plain)
        } header: {
            Text("Export")
        } footer: {
            Text("Backups are AES-256 encrypted with a password you choose. Keep it somewhere safe — it can't be recovered. On Linux/macOS the otpeek CLI imports the same file: otpeek import <file> --merge.")
        }
    }

    // MARK: - About

    @ViewBuilder
    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: appVersion)
            LabeledContent("Accounts", value: "\(appState.accounts.count)")
            LabeledContent("Folders", value: "\(appState.folders.count)")
        } header: {
            Text("About")
        }

        #if DEBUG
        Section {
            Button {
                _ = appState.addAccount(OtpAccount(
                    issuer: "Test Service",
                    accountName: "test@example.com",
                    secretKey: "JBSWY3DPEHPK3PXP"
                ))
            } label: {
                actionRow("Add Test Account", "plus.circle")
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                for account in appState.accounts { appState.deleteAccount(account) }
            } label: {
                actionRow("Clear All Accounts", "trash", tint: .red)
            }
            .buttonStyle(.plain)
        } header: {
            Text("Debug")
        }
        #endif
    }

    // MARK: - Row builders (consistent alignment)

    /// A toggle/label row: icon + title, with an optional secondary detail line.
    private func settingLabel(_ title: String, _ icon: String, detail: String? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    /// A tappable action row: icon + title, accent-tinted, full width.
    private func actionRow(_ title: String, _ icon: String, tint: Color = .accentColor) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).frame(width: 20)
            Text(title)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tint)
        .contentShape(Rectangle())
    }

    /// A navigation-style row (opens a sheet): title + trailing chevron.
    private func navRow(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(.tint).frame(width: 20)
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .contentShape(Rectangle())
    }

    // MARK: - iCloud availability

    /// Probes CloudKit for this build+account. Reports unavailable (rather than
    /// showing a dead toggle) when the app lacks the iCloud entitlement/container
    /// or the user isn't signed into iCloud.
    private func checkICloudAvailability() async {
        #if DEBUG
        // The demo/screenshot build is unsigned and has no iCloud entitlement, so
        // touching CloudKit would trap (not throw). Skip it in demo mode.
        if ProcessInfo.processInfo.arguments.contains("-otpeekDemo") {
            iCloudAvailable = false
            return
        }
        #endif
        let container = CKContainer(identifier: CloudKitSyncBackend.containerIdentifier)
        do {
            let status = try await container.accountStatus()
            iCloudAvailable = (status == .available)
        } catch {
            iCloudAvailable = false
        }
    }

    // MARK: - Backup export/import (v2 encrypted container)

    private func exportBackup() {
        guard let password = exportPassword else { return }
        exportPassword = nil
        guard !appLock.isLocked else { return }
        let generation = appLock.lockGeneration
        let destination = exportDestination

        // AppKit cannot reliably begin a save/share modal while the sheet's window is
        // still going away, so let that finish.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard !appLock.isLocked, generation == appLock.lockGeneration else { return }
            guard let data = appState.exportBackup(password: password) else {
                backupFeedback = BackupFeedback(
                    message: appState.lastError ?? "The encrypted backup could not be created.",
                    isError: true)
                appState.lastError = nil
                return
            }
            switch destination {
            case .save:  saveBackup(data)
            case .share: shareBackup(data)
            }
        }
    }

    /// 내보낸 컨테이너를 임시 디렉터리에 이름 있는 `.otpvault` 파일로 쓴다.
    /// 공유 시트/AirDrop 은 원시 Data 보다 파일 URL 일 때 확장자·파일명이 유지된다.
    private func writeTempBackup(_ data: Data) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OTP Backup.otpvault")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            backupFeedback = BackupFeedback(
                message: "The temporary backup file could not be written: \(error.localizedDescription)",
                isError: true)
            return nil
        }
    }

    /// The copy from before a WebDAV vault was joined does not have the codes of this vault.
    private func saveBackup(_ data: Data, hasAllCodes: Bool = true) {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "otpeek_backup.otpvault"
        if let type = UTType(filenameExtension: "otpvault") {
            panel.allowedContentTypes = [type]
        }
        presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                if hasAllCodes { appState.copyWasSaved() }
                backupFeedback = BackupFeedback(
                    message: "Encrypted backup saved as \(url.lastPathComponent).",
                    isError: false)
            } catch {
                backupFeedback = BackupFeedback(
                    message: "The backup file could not be saved: \(error.localizedDescription)",
                    isError: true)
            }
        }
        #else
        // iOS 에는 저장 패널이 없다: 공유 시트의 "파일에 저장"으로 저장한다.
        shareBackup(data, hasAllCodes: hasAllCodes)
        #endif
    }

    private func shareBackup(_ data: Data, hasAllCodes: Bool = true) {
        guard let url = writeTempBackup(data) else { return }
        #if os(macOS)
        let picker = NSSharingServicePicker(items: [url])
        if let view = presentationWindow?.contentView {
            picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        } else {
            backupFeedback = BackupFeedback(
                message: "No active window is available to present the share sheet.",
                isError: true)
        }
        #else
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activityVC.completionWithItemsHandler = { activity, completed, _, _ in
            // On the clipboard it is not kept anywhere.
            if completed, hasAllCodes, activity != .copyToPasteboard { appState.copyWasSaved() }
        }
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first,
           let rootVC = window.rootViewController {
            activityVC.popoverPresentationController?.sourceView = rootVC.view
            activityVC.popoverPresentationController?.sourceRect = CGRect(
                x: rootVC.view.bounds.midX, y: rootVC.view.bounds.midY, width: 0, height: 0)
            rootVC.present(activityVC, animated: true)
        }
        #endif
    }

    private func pickImportFile() {
        #if os(macOS)
        backupFeedback = nil
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let backupTypes = ["otpvault", "otpbackup"]
            .compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = backupTypes.isEmpty ? [.data] : backupTypes
        presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            switch BackupFile.read(url) {
            case .success(let data):
                pendingImportData = data
                backupPassword = ""
                importPasswordMessage = "Enter the password used to encrypt this backup."
                presentImportPasswordAfterDismiss()
            case .failure(let problem):
                pendingImportData = nil
                backupFeedback = BackupFeedback(message: problem.message, isError: true)
            }
        }
        #else
        backupFeedback = nil
        showingImportPicker = true
        #endif
    }

    #if os(macOS)
    /// Presents an AppKit file panel asynchronously. A sheet is preferred so the
    /// Settings window remains the modal owner; menu-bar-only mode can fall back
    /// to an app-modal panel when no key/main window is available.
    private func presentPanel(_ panel: NSSavePanel,
                              completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard !appLock.isLocked else { return }
        let generation = appLock.lockGeneration
        let guardedCompletion: (NSApplication.ModalResponse) -> Void = { response in
            guard !appLock.isLocked, generation == appLock.lockGeneration else { return }
            completion(response)
        }
        if let window = presentationWindow {
            panel.beginSheetModal(for: window, completionHandler: guardedCompletion)
        } else {
            panel.begin(completionHandler: guardedCompletion)
        }
    }

    private var presentationWindow: NSWindow? {
        NSApp.keyWindow
            ?? NSApp.mainWindow
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey })
    }
    #endif

    /// Presents the backup-password prompt on the next runloop. Presenting an
    /// `.alert` synchronously from a file-picker completion collides with the
    /// picker's dismissal and SwiftUI silently drops it — so defer past it.
    private func presentImportPasswordAfterDismiss() {
        let generation = appLock.lockGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard !appLock.isLocked, generation == appLock.lockGeneration else { return }
            showingImportPassword = true
        }
    }

    private func importBackup() {
        guard let data = pendingImportData else { return }
        let password = backupPassword
        backupPassword = ""
        showingImportPassword = false

        switch appState.importBackupChecked(data: data, password: password, merge: true) {
        case .success(let count):
            pendingImportData = nil
            importPasswordMessage = "Enter the password used to encrypt this backup."
            backupFeedback = BackupFeedback(
                message: "Imported \(count) account\(count == 1 ? "" : "s") successfully.",
                isError: false)
        case .wrongPassword:
            importPasswordMessage = "Incorrect backup password. Please try again."
            backupFeedback = BackupFeedback(
                message: "The backup password was incorrect.",
                isError: true)
            presentImportPasswordAfterDismiss()
        case .failure(let message):
            importPasswordMessage = message
            backupFeedback = BackupFeedback(message: message, isError: true)
            presentImportPasswordAfterDismiss()
        }
    }
}

// MARK: - Preview

#Preview {
    let appState = OtpStore()
    SettingsView()
        .environmentObject(appState)
        .environmentObject(appState.appLock)
        .environmentObject(StoreManager())
}
