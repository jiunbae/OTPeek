import Foundation
import Combine
import Darwin

/// 기존 뷰들이 `AppState` 라는 이름의 EnvironmentObject 를 사용하므로 alias 로 연결.
public typealias AppState = OtpStore

/// 앱 전역 데이터 저장소. Rust 코어의 `OtpClient` 를 감싸고, 모든 변경(mutation)은
/// 코어를 통해 볼트에 즉시 저장한 뒤 목록을 새로고침하고 위젯에 알림을 보낸다.
///
/// - 볼트 잠금 해제: Keychain 의 VMK 로 `openWithKey` (비밀번호 불필요)
/// - VMK 없음/볼트 없음: 온보딩(비밀번호 생성) 또는 레거시 마이그레이션으로 분기
@MainActor
public final class OtpStore: ObservableObject {

    // MARK: - Published (기존 AppState 호환)

    @Published public var accounts: [OtpAccount] = []
    @Published public var folders: [OtpFolder] = []
    @Published public var selectedAccount: OtpAccount?
    @Published public var selectedFolderId: String?      // nil = All Accounts
    @Published public var showingAddAccount = false
    @Published public var showingQRScanner = false
    @Published public var showingQRImageImport = false
    @Published public var showingAddFolder = false
    /// The page on how to get the codes back when this device is gone.
    @Published var showingKeepCopy = false
    /// The password that was just made, only until the page about the copy closes.
    var passwordForCopy: String?
    /// When the codes were last written to a file outside the app.
    @Published private(set) var copySavedAt: Date?
    /// The accounts known to be in a file or a synced vault too. Unknown for a vault from before this was noted.
    @Published private var keptElsewhere: Set<String>?
    /// Set once the chosen sync has worked, not when it is only turned on.
    @Published private(set) var syncWorked = false
    @Published private var lastSyncFailed = false
    /// The accounts in the last export, which more can join before it is saved.
    private var exportedIDs: Set<String> = []
    /// The guide that is open: how to bring codes from where they are now.
    @Published var moveInSource: MoveInSource?
    /// The guide to open once the vault is ready. A new website starts asking for codes as soon as
    /// one is typed there, so those codes must have a vault to go to.
    var guideAfterPassword: MoveInSource?
    /// Codes brought in on the first screen, before there is a vault to keep them. Only in memory:
    /// `finishOpen` puts them into the vault.
    @Published private var codesToSave: [CodeToSave] = []
    /// Other sheets that are open. An alert of the main window cannot appear over them.
    @Published var openSheets: Set<UUID> = []
    @Published public var searchText = ""

    // MARK: - Published (온보딩/상태)

    /// 볼트가 열려 정상 사용 가능한 상태.
    @Published public private(set) var isReady = false
    /// 볼트 파일이 이미 존재하는지 (마이그레이션/잠금해제 분기용).
    @Published public private(set) var vaultExists = false
    /// 레거시(v1) 데이터가 존재하는지.
    @Published public private(set) var hasLegacyData = false
    /// 마이그레이션 대상 레거시 계정 수.
    @Published public private(set) var legacyCount = 0
    /// 마지막 오류 메시지 (UI 알림용).
    @Published public var lastError: String?

    // MARK: - Published (iCloud 동기화)

    @Published public private(set) var iCloudSyncEnabled = false
    @Published private(set) var webDAVSyncEnabled = false
    @Published private(set) var automaticSyncEnabled = true
    @Published public private(set) var isSyncing = false
    @Published public private(set) var lastSyncStatus = "Never synced"

    /// 온보딩이 필요한 상태(=아직 준비되지 않음).
    public var needsOnboarding: Bool { !isReady }

    public let appLock = AppLock()

    // MARK: - Private

    private enum CodeToSave: Equatable { case uri(String, count: Int), account(OtpAccount) }
    private var client: OtpClient?
    private var webDAVConfiguration: WebDAVConfiguration?
    @Published private(set) var isRestoringVault = false
    private var syncTimer: Task<Void, Never>?
    private var lockObserver: AnyCancellable?
    private var pendingChanges = false
    #if os(macOS)
    private var syncForeground = true
    #else
    private var syncForeground = false
    #endif
    private static let syncInterval: Duration = .seconds(300)

    private let legacyAccountsKey = "otp_accounts"
    private let legacyFoldersKey = "otp_folders"
    private let syncEnabledKey = "icloudSyncEnabled"
    private let webDAVEnabledKey = "webDAVSyncEnabled"
    private let automaticSyncKey = "automaticVaultSync"
    private let webDAVRecoveryKey = "webDAVRecoveryBackupName"
    private let copySavedKey = "copySavedAt"
    private let keptElsewhereKey = "accountsKeptElsewhere"
    private let syncWorkedKey = "syncWorked"
    private static let legacyBackupMagic = Data("OTPB".utf8)

    private var legacyDefaults: UserDefaults? {
        UserDefaults(suiteName: VaultAccess.appGroupId)
    }

    public init() {
        #if DEBUG
        // App Store 스크린샷용 데모 모드: 실제 볼트 없이 샘플 계정을 보여준다.
        // (라이브 코드는 코어의 순수 함수로 계산되므로 클라이언트가 없어도 표시된다.)
        if ProcessInfo.processInfo.arguments.contains("-otpeekDemo") {
            seedDemoData()
            return
        }
        #endif
        automaticSyncEnabled = legacyDefaults?.object(forKey: automaticSyncKey) as? Bool ?? true
        lockObserver = appLock.$isLocked.dropFirst().sink { [weak self] locked in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if locked {
                    self.syncTimer?.cancel()
                } else {
                    self.scheduleAutomaticSync(after: .seconds(1))
                }
            }
        }
        vaultExists = VaultAccess.vaultExists
        detectLegacyData()
        openIfPossible()
    }

    #if DEBUG
    private func seedDemoData() {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        func a(_ issuer: String, _ name: String, _ secret: String, _ i: Int32,
               fav: Bool = false, folder: String? = nil) -> OtpAccount {
            OtpAccount(id: UUID().uuidString, otpType: .totp, secret: secret, issuer: issuer,
                       accountName: name, algorithm: .sha1, digits: 6, period: 30, counter: 0,
                       folderId: folder, isFavorite: fav, sortOrder: i, icon: nil, color: nil,
                       createdAt: now, updatedAt: now, deletedAt: nil)
        }
        func f(_ name: String, _ icon: String, _ color: String, _ i: Int32) -> OtpFolder {
            OtpFolder(id: UUID().uuidString, name: name, icon: icon, color: color,
                      sortOrder: i, createdAt: now, updatedAt: now, deletedAt: nil)
        }
        let work = f("Work", "briefcase.fill", "#5856D6", 0)
        let personal = f("Personal", "house.fill", "#34C759", 1)
        folders = [work, personal]
        accounts = [
            a("GitHub", "octocat", "JBSWY3DPEHPK3PXP", 0, fav: true, folder: work.id),
            a("Google", "you@gmail.com", "KRSXG5CTMVRXEZLU", 1, fav: true, folder: personal.id),
            a("Amazon", "shopping@gmail.com", "MFRGGZDFMZTWQ2LK", 2, folder: work.id),
            a("AWS", "ops@company.com", "NBSWY3DPO5XXE3DE", 3, folder: work.id),
            a("GitLab", "dev@company.com", "GEZDGNBVGY3TQOJQ", 4, folder: work.id),
            a("Jira", "team@company.com", "JBSWY3DPEHPK3PXR", 5, folder: work.id),
            a("Figma", "design@company.com", "KRSXG5CTMVRXEZLW", 6, folder: work.id),
            a("Slack", "you@company.com", "ONXW2ZLUNBUW4ZY7", 7, folder: personal.id),
            a("Dropbox", "files@gmail.com", "JBSWY3DPEHPK3PXQ", 8, folder: personal.id),
            a("Spotify", "music@gmail.com", "KRSXG5CTMVRXEZLV", 9, folder: personal.id),
            a("Netflix", "watch@gmail.com", "MFRGGZDFMZTWQ2LM", 10, folder: personal.id),
            a("Steam", "gamer@gmail.com", "NBSWY3DPO5XXE3DG", 11, folder: personal.id),
            a("Notion", "team@notion.so", "MFRGGZDFMZTWQ2LL", 12),
            a("Reddit", "u/anon", "NBSWY3DPO5XXE3DF", 13),
            a("Discord", "gamer", "GEZDGNBVGY3TQOJR", 14),
            a("Twitch", "streamer", "JBSWY3DPEHPK3PXS", 15),
            a("PayPal", "pay@gmail.com", "KRSXG5CTMVRXEZLX", 16),
        ]
        vaultExists = true
        isReady = true
    }
    #endif

    // MARK: - 볼트 열기 / 온보딩

    /// VMK 가 있으면 자동으로 볼트를 연다. 실패 시 온보딩으로 남는다.
    private func openIfPossible() {
        guard let path = VaultAccess.vaultPath else {
            lastError = "App Group container unavailable"
            return
        }
        guard vaultExists, let vmk = KeychainHelper.shared.loadVMK() else {
            return  // 온보딩 필요
        }
        do {
            let client = try OtpClient.openWithKey(vaultPath: path, vmk: vmk)
            finishOpen(client)
        } catch {
            lastError = describe(error)
        }
    }

    /// How many accounts wait for the vault.
    var codesToSaveCount: Int {
        codesToSave.reduce(0) { sum, code in
            if case .uri(_, let count) = code { sum + count } else { sum + 1 }
        }
    }

    private var hasNoVaultYet: Bool { client == nil && !vaultExists && !isReady }

    /// Checked now, so that a code that cannot be read is reported while it is still at hand.
    private func saveLater(_ uri: String) -> String? {
        let count: Int
        if uri.hasPrefix("otpauth-migration://"), let export = exportQrCode(uri: uri) {
            count = Int(export.accounts)
        } else {
            do { _ = try parseOtpauthUri(uri: uri, nowMs: 0) } catch { return describe(error) }
            count = 1
        }
        saveLater(.uri(uri, count: count))
        return nil
    }

    private func saveLater(_ code: CodeToSave) {
        if !codesToSave.contains(code) { codesToSave.append(code) }
    }

    /// The core skips accounts of an export that are already there, but not single ones.
    private func save(_ code: CodeToSave, in client: OtpClient) throws {
        let single: OtpAccount
        switch code {
        case .account(let account): single = account
        case .uri(let uri, _):
            guard let account = try? parseOtpauthUri(uri: uri, nowMs: 0) else {
                _ = try client.addFromUri(uri: uri)
                return
            }
            single = account
        }
        guard !client.listAccounts().contains(where: { Self.isSameLogin($0, single) }) else { return }
        if case .uri(let uri, _) = code { _ = try client.addFromUri(uri: uri) } else { _ = try client.addAccount(account: single) }
    }

    private func finishOpen(_ client: OtpClient, isNew: Bool = false, fromFile: Bool = false) {
        // Before the waiting codes join them, which are not in the file.
        if isNew || fromFile {
            forgetCopies()
            keepNote(of: Set(client.listAccounts().map(\.id)))
        }
        // Restored codes need no guide on how to bring them.
        moveInSource = isNew ? guideAfterPassword : nil
        guideAfterPassword = nil
        let all = codesToSaveCount
        var problem: String?
        codesToSave = codesToSave.filter { code in
            do { try save(code, in: client); return false } catch { problem = describe(error); return true }
        }
        if let problem {
            lastError = "\(codesToSaveCount) of \(all) codes could not be saved. Add them again from the app they came from. \(problem)"
        }
        codesToSave = []
        self.client = client
        self.isReady = true
        self.vaultExists = true
        copySavedAt = legacyDefaults?.object(forKey: copySavedKey) as? Date
        keptElsewhere = legacyDefaults?.stringArray(forKey: keptElsewhereKey).map(Set.init)
        syncWorked = legacyDefaults?.bool(forKey: syncWorkedKey) ?? false
        restoreSyncPreference()
        refresh()
        // 생성/잠금해제/복원 직후 위젯이 "No accounts" 에 머물지 않도록 바로 새로고침.
        VaultAccess.notifyChange()
        scheduleAutomaticSync(after: .seconds(1))
    }

    /// 새 볼트 생성 (기존 데이터 없음).
    public func createVault(password: String) {
        guard canAccessVault() else { return }
        guard !vaultExists, !VaultAccess.vaultExists else {
            // Created since this screen appeared, for example by another copy of the app.
            vaultExists = true
            lastError = "This device already has a vault. Unlock it with its master password."
            return
        }
        guard let path = VaultAccess.vaultPath else {
            lastError = "App Group container unavailable."
            return
        }
        do {
            let client = try OtpClient.create(vaultPath: path, masterPassword: password)
            KeychainHelper.shared.saveVMK(client.vaultKey())
            finishOpen(client, isNew: true)
        } catch {
            lastError = describe(error)
        }
    }

    /// The last export was written to a file outside the app.
    func copyWasSaved() {
        let now = Date()
        copySavedAt = now
        legacyDefaults?.set(now, forKey: copySavedKey)
        keepNote(of: exportedIDs)
    }

    private func keepNote(of ids: Set<String>) {
        keptElsewhere = ids
        legacyDefaults?.set(Array(ids), forKey: keptElsewhereKey)
    }

    /// Another vault is in place now, and what was noted about the old one says nothing about it.
    private func forgetCopies() {
        copySavedAt = nil
        keptElsewhere = nil
        legacyDefaults?.removeObject(forKey: copySavedKey)
        legacyDefaults?.removeObject(forKey: keptElsewhereKey)
        noteSync(worked: false)
    }

    private func noteSync(worked: Bool) {
        syncWorked = worked
        legacyDefaults?.set(worked, forKey: syncWorkedKey)
    }

    var isSynced: Bool { (iCloudSyncEnabled || webDAVSyncEnabled) && syncWorked }

    /// Codes that would be gone with this device. False if that is not known.
    var hasCodesOnlyHere: Bool {
        // A new code is on its way for a moment, unless nothing sends it.
        if isSynced, hasSyncBackend, automaticSyncEnabled, !lastSyncFailed { return false }
        guard let keptElsewhere else { return false }
        return accounts.contains { !keptElsewhere.contains($0.id) }
    }

    /// Whether this is so for every code.
    var keepsNothingElsewhere: Bool { hasCodesOnlyHere && !accounts.contains { keptElsewhere?.contains($0.id) == true } }

    /// 새 볼트 생성 + 레거시 데이터 마이그레이션.
    public func createVaultAndMigrate(password: String) {
        guard canAccessVault() else { return }
        guard let destination = VaultAccess.vaultURL else {
            lastError = "App Group container unavailable."
            return
        }
        let files = FileManager.default
        do {
            guard !files.fileExists(atPath: destination.path) else {
                vaultExists = true
                throw LegacyMigrationError("A vault already exists. Unlock it with its master password.")
            }
            let (accounts, folders) = try readLegacyData()
            let staging = destination.deletingLastPathComponent()
                .appendingPathComponent(".migration-\(UUID().uuidString)", isDirectory: true)
            try files.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: staging) }

            let stagedVault = staging.appendingPathComponent(VaultAccess.vaultFileName)
            let staged = try OtpClient.create(vaultPath: stagedVault.path, masterPassword: password)
            try migrateLegacyData(accounts: accounts, folders: folders, into: staged)
            let key = staged.vaultKey()
            let verified = try OtpClient.openWithKey(vaultPath: stagedVault.path, vmk: key)
            guard verified.listAccounts().count == accounts.count,
                  verified.listFolders().count == folders.count else {
                throw LegacyMigrationError("The encrypted vault did not contain all the migrated records.")
            }

            // Both paths are on the same volume. Moving refuses to replace an existing vault.
            try files.moveItem(at: stagedVault, to: destination)
            vaultExists = true
            hasLegacyData = false
            legacyCount = 0
            guard KeychainHelper.shared.saveVMK(key) else {
                lastError = "Migration succeeded, but the vault key could not be saved. Unlock with your master password."
                return
            }
            finishOpen(try OtpClient.openWithKey(vaultPath: destination.path, vmk: key))
            lastError = nil
        } catch {
            vaultExists = files.fileExists(atPath: destination.path)
            lastError = "Migration failed: \(describe(error))"
        }
    }

    /// 볼트는 있으나 VMK 가 없는 경우: 비밀번호로 잠금 해제 후 VMK 재캐시.
    public func unlock(password: String) {
        guard canAccessVault(), let path = VaultAccess.vaultPath else { return }
        do {
            let client = try OtpClient.openWithPassword(vaultPath: path, masterPassword: password)
            KeychainHelper.shared.saveVMK(client.vaultKey())
            lastError = nil
            finishOpen(client)
        } catch {
            lastError = describe(error)
        }
    }

    /// 백업/iCloud 블롭에서 이 기기로 복원 (새 기기 부트스트랩).
    /// 복원 성공 여부를 반환한다(호출부가 성공했을 때만 후속 동작을 하도록).
    @discardableResult
    public func restore(blob: Data, password: String, fromFile: Bool = false) -> Bool {
        guard canAccessVault(), let path = VaultAccess.vaultPath else { return false }
        guard !isSyncing else {
            lastError = "Wait for vault sync to finish, then try again."
            return false
        }
        guard !VaultAccess.vaultExists else {
            // Created since this screen appeared, for example by another copy of the app.
            vaultExists = true
            lastError = "This device already has a vault. Unlock it with its master password."
            return false
        }
        guard !blob.starts(with: Self.legacyBackupMagic) else {
            lastError = "This backup is from an earlier version. Create a vault first, then import it in Settings."
            return false
        }
        do {
            let client = try OtpClient.restore(vaultPath: path, blob: blob, masterPassword: password)
            KeychainHelper.shared.saveVMK(client.vaultKey())
            lastError = nil
            finishOpen(client, fromFile: fromFile)
            return true
        } catch {
            lastError = describe(error)
            return false
        }
    }

    /// `replacingLocalVault` is for Settings, where the user agreed to give up the vault that is
    /// open. The first screen must never replace one.
    public func restoreFromICloud(password: String, replacingLocalVault: Bool = false) {
        restoreRemoteVault(label: "iCloud", makeBackend: { CloudKitSyncBackend() }) { blob in
            let restored = replacingLocalVault && VaultAccess.vaultExists
                ? self.replaceLocalVault(blob: blob, password: password)
                : self.restore(blob: blob, password: password)
            guard restored else { return false }
            self.setICloudSync(enabled: true)
            return true
        }
    }

    func restoreFromWebDAV(_ configuration: WebDAVConfiguration, password: String) {
        restoreRemoteVault(label: "WebDAV", makeBackend: { WebDAVSyncBackend(configuration) }) { blob in
            self.joinWebDAVVault(blob: blob, password: password, configuration: configuration)
        }
    }

    private func restoreRemoteVault(label: String, makeBackend: @escaping @Sendable () -> any SyncBackend,
                                    apply: @escaping (Data) -> Bool) {
        guard !isSyncing, canAccessVault() else { return }
        guard VaultAccess.vaultPath != nil else {
            lastError = "App Group container unavailable."
            return
        }
        lastError = nil
        isSyncing = true
        isRestoringVault = true
        syncTimer?.cancel()
        lastSyncStatus = "Fetching from \(label)…"
        let generation = appLock.lockGeneration
        Task {
            let fetched = await Self.runCloudWork { Result { try makeBackend().fetch() } }
            isSyncing = false
            isRestoringVault = false
            defer { scheduleAutomaticSync(after: Self.syncInterval) }
            guard !appLock.isLocked, generation == appLock.lockGeneration else {
                lastSyncStatus = "Restore interrupted. Unlock OTPeek and try again."
                lastError = lastSyncStatus
                return
            }
            switch fetched {
            case .failure(let error):
                lastError = describe(error)
                lastSyncStatus = "Restore failed: \(describe(error))"
            case .success(nil):
                lastError = "No \(label) vault exists yet. Sync from your first device, then try again."
                lastSyncStatus = "No \(label) vault found."
            case .success(.some(let blob)):
                if !apply(blob.data) { lastSyncStatus = lastError ?? "\(label) restore failed." }
            }
        }
    }

    /// Puts a remote vault in the place of the open one. The remote copy is written and opened
    /// next to it first, so a wrong password or a full disk leaves the open vault as it was.
    private func replaceLocalVault(blob: Data, password: String) -> Bool {
        guard let destination = VaultAccess.vaultURL else { return false }
        let files = FileManager.default
        let directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".icloud-restore-\(UUID().uuidString)", isDirectory: true)
        do {
            let originalBlob = try Data(contentsOf: destination)
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: directory) }
            let stagedURL = directory.appendingPathComponent(VaultAccess.vaultFileName)
            let key = try OtpClient.restore(vaultPath: stagedURL.path, blob: blob, masterPassword: password).vaultKey()
            try Self.replaceVault(at: destination, with: stagedURL, originalBlob: originalBlob, recoveryURL: nil)
            forgetCopies()
            lastError = nil
            if !KeychainHelper.shared.saveVMK(key) {
                lastError = "The iCloud vault was restored, but its key could not be saved. Use its master password to unlock next time."
            }
            do {
                finishOpen(try OtpClient.openWithKey(vaultPath: destination.path, vmk: key))
            } catch {
                // The file is installed, so the open copy of the old vault must not be used any more.
                client = nil
                isReady = false
                accounts = []
                folders = []
                VaultAccess.notifyChange()
                throw error
            }
            return true
        } catch {
            lastError = describe(error)
            return false
        }
    }

    /// Stage and authenticate the server copy before replacing a local vault.
    /// For independently created vaults, import local records and retain an encrypted recovery copy.
    private func joinWebDAVVault(blob: Data, password: String, configuration: WebDAVConfiguration) -> Bool {
        guard let destination = VaultAccess.vaultURL else { return false }
        let files = FileManager.default
        let recoveryName = "pre-webdav-\(UUID().uuidString).otpvault"
        let directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".webdav-restore-\(UUID().uuidString)", isDirectory: true)
        let previousConfiguration = webDAVConfiguration
        var credentialsChanged = false
        var installed = false
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: directory) }
            let stagedURL = directory.appendingPathComponent(VaultAccess.vaultFileName)
            let staged = try OtpClient.restore(vaultPath: stagedURL.path, blob: blob, masterPassword: password)
            let key = staged.vaultKey()
            let local = client
            var originalBlob: Data?
            if let local, local.vaultKey() != key {
                originalBlob = try Data(contentsOf: destination)
                try local.reload()
                var folderIDs: [String: String] = [:]
                // Independent vaults can contain overlapping IDs and deletion history.
                // A device restored from a backup of the same vault holds the same records, though.
                let stagedFolders = Dictionary(staged.listFolders().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for var folder in local.listFolders() {
                    let originalID = folder.id
                    if stagedFolders[originalID]?.name == folder.name {
                        folderIDs[originalID] = originalID
                        continue
                    }
                    folder.id = ""
                    folderIDs[originalID] = try staged.addFolder(folder: folder).id
                }
                for var account in local.listAccounts() {
                    if var same = staged.getAccount(id: account.id), Self.isSameLogin(same, account) {
                        // A lower HOTP counter would repeat codes that were already used.
                        if account.type == .hotp, account.counter > same.counter {
                            same.counter = account.counter
                            _ = try staged.updateAccount(account: same)
                        }
                        continue
                    }
                    account.id = ""
                    account.folderId = account.folderId.flatMap { folderIDs[$0] }
                    _ = try staged.addAccount(account: account)
                }
            }

            guard KeychainHelper.shared.saveWebDAVConfiguration(configuration) else {
                throw OtpError.Backend(msg: "WebDAV credentials could not be saved to Keychain.")
            }
            credentialsChanged = true
            if let local, local.vaultKey() == key {
                useWebDAV(configuration, with: local)
                return true
            }

            if let originalBlob {
                let recoveryURL = destination.deletingLastPathComponent().appendingPathComponent(recoveryName)
                try Self.replaceVault(at: destination, with: stagedURL, originalBlob: originalBlob,
                                      recoveryURL: recoveryURL)
                legacyDefaults?.set(recoveryName, forKey: webDAVRecoveryKey)
            } else {
                try files.moveItem(at: stagedURL, to: destination)
            }
            installed = true
            vaultExists = true
            forgetCopies()
            persistWebDAVSelection(configuration)
            if !KeychainHelper.shared.saveVMK(key) {
                lastError = "The WebDAV vault was restored, but its key could not be saved. Use its master password to unlock next time."
            }
            do {
                let joined = try OtpClient.openWithKey(vaultPath: destination.path, vmk: key)
                finishOpen(joined)
            } catch {
                // The file is installed. Require the server vault's password if the key cannot be reopened.
                client = nil
                isReady = false
                accounts = []
                folders = []
                VaultAccess.notifyChange()
                throw error
            }
            syncNow()
            return true
        } catch {
            if credentialsChanged && !installed {
                if let previousConfiguration {
                    _ = KeychainHelper.shared.saveWebDAVConfiguration(previousConfiguration)
                } else {
                    KeychainHelper.shared.deleteWebDAVConfiguration()
                }
            }
            vaultExists = VaultAccess.vaultExists
            lastError = describe(error)
            return false
        }
    }

    private static func isSameLogin(_ a: OtpAccount, _ b: OtpAccount) -> Bool {
        a.deletedAt == nil && b.deletedAt == nil && a.secret == b.secret
            && a.issuer == b.issuer && a.accountName == b.accountName
            && a.otpType == b.otpType && a.algorithm == b.algorithm
            && a.digits == b.digits && a.period == b.period
    }

    private static func replaceVault(at destination: URL, with staged: URL, originalBlob: Data,
                                     recoveryURL: URL?) throws {
        // Use the Rust vault writer's sidecar so another instance cannot write during the switch.
        let lockURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).lock")
        let descriptor = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0,
              try Data(contentsOf: destination) == originalBlob else {
            throw OtpError.Backend(msg: "The local vault changed or is being written. Try again.")
        }
        let files = FileManager.default
        if let recoveryURL { try files.copyItem(at: destination, to: recoveryURL) }
        guard rename(staged.path, destination.path) == 0 else {
            let failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            if let recoveryURL { try? files.removeItem(at: recoveryURL) }
            throw failure
        }
    }

    private var webDAVRecoveryURL: URL? {
        guard let name = legacyDefaults?.string(forKey: webDAVRecoveryKey),
              name.hasPrefix("pre-webdav-"), !name.contains("/") else { return nil }
        return VaultAccess.vaultURL?.deletingLastPathComponent().appendingPathComponent(name)
    }

    var hasWebDAVRecoveryBackup: Bool {
        guard let url = webDAVRecoveryURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func webDAVRecoveryBackup() throws -> Data {
        guard canAccessVault(), let url = webDAVRecoveryURL else {
            throw OtpError.Backend(msg: "No WebDAV recovery copy is available.")
        }
        return try Data(contentsOf: url)
    }

    /// 로컬 볼트와 캐시된 VMK 를 지우고 온보딩(복원 가능 상태)으로 되돌린다.
    ///
    /// `WrongKey` 로 동기화가 막힌 기기(원격과 다른 VMK 로 생성됨)를 iCloud 에서 다시
    /// 복원하기 위한 복구 경로다. 원격(iCloud)은 건드리지 않는다.
    /// 주의: 이 기기에만 있고 아직 동기화되지 않은 계정은 사라진다.
    public func resetForRestore() {
        guard !isSyncing, canAccessVault() else { return }
        client?.clearSyncBackend()
        client = nil
        isReady = false
        accounts = []
        folders = []
        iCloudSyncEnabled = false
        webDAVSyncEnabled = false
        webDAVConfiguration = nil
        syncTimer?.cancel()
        legacyDefaults?.set(false, forKey: syncEnabledKey)
        legacyDefaults?.set(false, forKey: webDAVEnabledKey)
        KeychainHelper.shared.deleteWebDAVConfiguration()
        KeychainHelper.shared.deleteVMK()
        forgetCopies()
        if let path = VaultAccess.vaultPath {
            try? FileManager.default.removeItem(atPath: path)
        }
        vaultExists = false
        lastError = nil
        lastSyncStatus = "Never synced"
        // 지워진 볼트의 코드를 위젯이 계속 보여주지 않도록.
        VaultAccess.notifyChange()
    }

    // MARK: - 새로고침

    public func refresh() {
        guard let client else { return }
        accounts = client.listAccounts()
        folders = client.listFolders()
    }

    /// 위젯 등 외부 프로세스 변경 반영.
    public func reloadFromDisk() {
        guard !isSyncing, let client else { return }
        do {
            try client.reload()
            refresh()
        } catch {
            lastError = describe(error)
        }
    }

    // 기존 호출부 호환 (AppState.loadAccounts / loadFolders)
    public func loadAccounts() { refresh() }
    public func loadFolders() { refresh() }

    // MARK: - 계정 mutation

    /// Returns why nothing was added, or nil. A screen must stay open on failure: the
    /// user may delete the original once it closes.
    public func addAccount(_ account: OtpAccount) -> String? {
        if hasNoVaultYet { saveLater(.account(account)); return nil }
        return attempt { _ = try $0.addAccount(account: account) }
    }

    /// Same as `addAccount`, for otpauth:// and otpauth-migration:// URIs.
    public func addFromUri(_ uri: String) -> String? {
        if hasNoVaultYet { return saveLater(uri) }
        return attempt { _ = try $0.addFromUri(uri: uri) }
    }

    public func updateAccount(_ account: OtpAccount) {
        if let message = saveAccount(account) { lastError = message }
    }

    /// Same as `updateAccount`, but returns the error so that an editor can stay open.
    func saveAccount(_ account: OtpAccount) -> String? {
        attempt { client in
            var updated = account
            // An edit sheet may have captured this account before a HOTP copy.
            if account.type == .hotp, let current = client.getAccount(id: account.id) {
                updated.counter = current.counter
            }
            _ = try client.updateAccount(account: updated)
        }
    }

    public func deleteAccount(_ account: OtpAccount) {
        perform { try $0.deleteAccount(id: account.id) }
    }

    public func toggleFavorite(_ account: OtpAccount) {
        var updated = account
        updated.isFavorite.toggle()
        updateAccount(updated)
    }

    public func moveAccount(_ account: OtpAccount, toFolder folderId: String?) {
        var updated = account
        updated.folderId = folderId
        updateAccount(updated)
    }

    // MARK: - 폴더 mutation

    /// Returns why the folder was not saved, or nil.
    public func addFolder(_ folder: OtpFolder) -> String? {
        attempt { _ = try $0.addFolder(folder: folder) }
    }

    public func updateFolder(_ folder: OtpFolder) -> String? {
        attempt { _ = try $0.updateFolder(folder: folder) }
    }

    public func deleteFolder(_ folder: OtpFolder) {
        perform { try $0.deleteFolder(id: folder.id) }
    }

    // MARK: - 백업 (SettingsView)

    public func exportBackup(password: String) -> Data? {
        guard canAccessVault() else { return nil }
        guard let client = client else {
            lastError = "Vault is not open."
            return nil
        }
        do {
            // An earlier error stays: it may say that some codes are not in here.
            let data = try client.exportBackup(password: password)
            exportedIDs = Set(client.listAccounts().map(\.id))
            return data
        } catch {
            lastError = describe(error)
            return nil
        }
    }

    /// 백업/`.otpvault` 파일 가져오기 결과. UI 가 가져온 개수 피드백과 "비밀번호 오류 → 재시도"
    /// 를 구분해서 보여줄 수 있도록 성공(개수) / 비밀번호 오류 / 기타 실패를 나눠서 반환한다.
    public enum ImportOutcome {
        case success(Int)
        case wrongPassword
        case failure(String)
    }

    public func importBackupChecked(data: Data, password: String, merge: Bool) -> ImportOutcome {
        guard canAccessVault() else { return .failure(lastError ?? "Vault unavailable.") }
        guard let client else { return .failure("Vault is not open.") }
        // Even an empty vault: deletions on the server are newer than the backup.
        guard merge || !(iCloudSyncEnabled || webDAVSyncEnabled) else {
            return .failure("Sync is on, so the next sync could undo a replacement. " +
                            "Merge the backup instead, or turn sync off and leave it off.")
        }
        do {
            // v2 containers begin with "OTPVAULT"; legacy v1 `.otpbackup`
            // files begin with "OTPB". The picker accepts both formats, so
            // route legacy data to its compatible decoder instead of reporting
            // a misleading corrupt-v2 error.
            let count: UInt32
            if data.starts(with: Self.legacyBackupMagic) {
                count = try client.importBackupV1(data: data, password: password, merge: merge)
            } else {
                count = try client.importBackup(data: data, password: password, merge: merge)
            }
            refresh()
            VaultAccess.notifyChange()
            localVaultDidChange()
            return .success(Int(count))
        } catch OtpError.WrongPassword {
            return .wrongPassword
        } catch {
            return .failure(describe(error))
        }
    }

    // MARK: - 코드 (필요 시 코어 경유)

    /// 계정의 현재 코드. HOTP 는 코어에서 카운터 증가 없이 peek.
    public func code(for account: OtpAccount, at date: Date = Date()) -> String? {
        guard !appLock.isLocked else { return nil }
        if let local = account.generateCode(at: date) { return local }
        guard let client else { return nil }
        let ms = Int64(date.timeIntervalSince1970 * 1000)
        return (try? client.code(id: account.id, unixTimeMs: ms))?.code
    }

    /// Returns a fresh code for an explicit copy. HOTP must persist the increment first.
    func codeForCopy(accountID: String) throws -> String {
        guard !appLock.isLocked else {
            throw OtpError.Auth(msg: "Unlock OTPeek before copying a code.")
        }
        guard let account = accounts.first(where: { $0.id == accountID }) else {
            throw OtpError.NotFound(id: accountID)
        }
        if account.type == .totp {
            guard let code = account.generateCode() else {
                throw OtpError.InvalidParameter(msg: "Could not generate a TOTP code.")
            }
            return code
        }
        guard canAccessVault(), let client else {
            throw OtpError.Backend(msg: lastError ?? "Vault is not open.")
        }
        guard let current = client.getAccount(id: accountID), current.counter < UInt64.max else {
            throw OtpError.InvalidParameter(msg: "The HOTP counter cannot be advanced.")
        }
        do {
            let code = try client.nextHotp(id: accountID)
            refresh()
            VaultAccess.notifyChange()
            localVaultDidChange()
            return code.code
        } catch {
            // Refresh the snapshot before retrying an advance from a stale client.
            reloadFromDisk()
            throw error
        }
    }

    // MARK: - Vault sync

    private var hasSyncBackend: Bool { iCloudSyncEnabled || webDAVConfiguration != nil }

    var savedWebDAVConfiguration: WebDAVConfiguration? { webDAVConfiguration }

    private func restoreSyncPreference() {
        webDAVSyncEnabled = legacyDefaults?.bool(forKey: webDAVEnabledKey) ?? false
        iCloudSyncEnabled = !webDAVSyncEnabled && (legacyDefaults?.bool(forKey: syncEnabledKey) ?? false)
        if webDAVSyncEnabled {
            webDAVConfiguration = KeychainHelper.shared.loadWebDAVConfiguration()
            if let configuration = webDAVConfiguration {
                client?.setSyncBackend(backend: WebDAVSyncBackend(configuration))
            } else {
                lastSyncStatus = "WebDAV credentials are unavailable. Reconnect in Settings."
            }
        } else {
            webDAVConfiguration = nil
            if iCloudSyncEnabled {
                client?.setSyncBackend(backend: CloudKitSyncBackend())
            }
        }
    }

    public func setICloudSync(enabled: Bool) {
        guard !isSyncing, canAccessVault(), let client else { return }
        if enabled {
            webDAVSyncEnabled = false
            webDAVConfiguration = nil
            legacyDefaults?.set(false, forKey: webDAVEnabledKey)
            KeychainHelper.shared.deleteWebDAVConfiguration()
        }
        iCloudSyncEnabled = enabled
        noteSync(worked: false)
        legacyDefaults?.set(enabled, forKey: syncEnabledKey)
        if enabled {
            client.setSyncBackend(backend: CloudKitSyncBackend())
            syncNow()
        } else if !webDAVSyncEnabled {
            client.clearSyncBackend()
            syncTimer?.cancel()
            lastSyncStatus = "Sync off"
        }
    }

    func configureWebDAV(_ configuration: WebDAVConfiguration) {
        guard !isSyncing, canAccessVault(), let client else { return }
        guard KeychainHelper.shared.saveWebDAVConfiguration(configuration) else {
            lastSyncStatus = "WebDAV credentials could not be saved to Keychain."
            return
        }
        useWebDAV(configuration, with: client)
    }

    private func useWebDAV(_ configuration: WebDAVConfiguration, with client: OtpClient) {
        persistWebDAVSelection(configuration)
        client.setSyncBackend(backend: WebDAVSyncBackend(configuration))
        syncNow()
    }

    private func persistWebDAVSelection(_ configuration: WebDAVConfiguration) {
        iCloudSyncEnabled = false
        webDAVSyncEnabled = true
        webDAVConfiguration = configuration
        noteSync(worked: false)
        legacyDefaults?.set(false, forKey: syncEnabledKey)
        legacyDefaults?.set(true, forKey: webDAVEnabledKey)
    }

    func disconnectWebDAV() {
        guard !isSyncing, canAccessVault(), webDAVSyncEnabled else { return }
        guard KeychainHelper.shared.deleteWebDAVConfiguration() else {
            lastSyncStatus = "WebDAV credentials could not be removed from Keychain."
            return
        }
        webDAVSyncEnabled = false
        webDAVConfiguration = nil
        legacyDefaults?.set(false, forKey: webDAVEnabledKey)
        client?.clearSyncBackend()
        syncTimer?.cancel()
        lastSyncStatus = "Sync off"
    }

    func setAutomaticSync(enabled: Bool) {
        automaticSyncEnabled = enabled
        legacyDefaults?.set(enabled, forKey: automaticSyncKey)
        scheduleAutomaticSync(after: .seconds(1))
    }

    func setSyncForeground(_ active: Bool) {
        syncForeground = active
        scheduleAutomaticSync(after: .seconds(1))
    }

    private func scheduleAutomaticSync(after delay: Duration) {
        syncTimer?.cancel()
        syncTimer = nil
        guard automaticSyncEnabled, syncForeground, !appLock.isLocked,
              hasSyncBackend, !isSyncing, client != nil else { return }
        syncTimer = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.startSync(manual: false)
        }
    }

    private func localVaultDidChange() {
        pendingChanges = true
        scheduleAutomaticSync(after: .seconds(2))
    }

    public func syncNow() { startSync(manual: true) }

    private func startSync(manual: Bool) {
        guard !isSyncing, !appLock.isLocked, hasSyncBackend, let client else { return }
        syncTimer?.cancel()
        syncTimer = nil
        isSyncing = true
        pendingChanges = false
        lastSyncStatus = "Syncing…"
        let service = webDAVSyncEnabled ? "WebDAV" : "iCloud"
        Task {
            let result = await Self.runCloudWork {
                Result { try client.sync(unixTimeMs: Int64(Date().timeIntervalSince1970 * 1000)) }
            }
            isSyncing = false
            if case .failure = result { lastSyncFailed = true } else { lastSyncFailed = false }
            switch result {
            case .success(let outcome):
                lastSyncStatus = "Synced at \(Date().formatted(date: .omitted, time: .shortened))"
                if outcome.pulled {
                    refresh()
                    VaultAccess.notifyChange()
                }
                noteSync(worked: true)
                // A code added meanwhile goes with the next sync.
                if !pendingChanges {
                    let kept = keptElsewhere ?? [], synced = Set(accounts.map(\.id))
                    if copySavedAt != nil, !synced.isSubset(of: kept) { // the saved file is no longer complete
                        copySavedAt = nil
                        legacyDefaults?.removeObject(forKey: copySavedKey)
                    }
                    keepNote(of: kept.union(synced))
                }
            case .failure(OtpError.WrongKey):
                let message = "The \(service) vault uses a different key. Back up your local accounts before joining that vault."
                lastSyncStatus = message
                noteSync(worked: false)
                if manual { lastError = message }
            case .failure(let error):
                lastSyncStatus = "Sync failed: \(describe(error))"
            }
            scheduleAutomaticSync(after: pendingChanges ? .seconds(2) : Self.syncInterval)
        }
    }

    private static func runCloudWork<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work())
            }
        }
    }

    // MARK: - 계산 프로퍼티 (기존 AppState 호환)

    public var filteredAccounts: [OtpAccount] {
        var result = accounts
        if let folderId = selectedFolderId {
            result = result.filter { $0.folderId == folderId }
        }
        if !searchText.isEmpty {
            result = result.filter { account in
                account.issuerText.localizedCaseInsensitiveContains(searchText) ||
                account.accountName.localizedCaseInsensitiveContains(searchText)
            }
        }
        return result
    }

    public var favoriteAccounts: [OtpAccount] { filteredAccounts.filter { $0.isFavorite } }
    public var regularAccounts: [OtpAccount] { filteredAccounts.filter { !$0.isFavorite } }
    /// Includes accounts whose folder was deleted on another device.
    public var unfolderedAccounts: [OtpAccount] { accounts.filter { !isInFolder($0) } }

    public func isInFolder(_ account: OtpAccount) -> Bool {
        folders.contains { $0.id == account.folderId }
    }

    public func accountCount(inFolder folderId: String) -> Int {
        accounts.filter { $0.folderId == folderId }.count
    }

    // MARK: - 내부 헬퍼

    /// 변경 실행 → 새로고침 → 위젯 알림. 실패 시 lastError 설정.
    private func perform(_ action: (OtpClient) throws -> Void) {
        if let message = attempt(action) { lastError = message }
    }

    private func attempt(_ action: (OtpClient) throws -> Void) -> String? {
        if let accessProblem { return accessProblem }
        guard let client else { return "Vault is not open." }
        do {
            try action(client)
            refresh()
            VaultAccess.notifyChange()
            localVaultDidChange()
            return nil
        } catch {
            return describe(error)
        }
    }

    private func canAccessVault() -> Bool {
        guard let accessProblem else { return true }
        lastError = accessProblem
        return false
    }

    private var accessProblem: String? {
        if appLock.isLocked { return "Unlock OTPeek to access the vault." }
        // Rust checks its on-disk revision when committing a sync. A restore can replace the entire vault.
        if isRestoringVault { return "Wait for the vault restore to finish, then try again." }
        return nil
    }

    nonisolated private func describe(_ error: Error) -> String {
        userMessage(for: error)
    }

    // MARK: - 레거시 마이그레이션

    private var legacySource: UserDefaults? {
        var candidates = [legacyDefaults, UserDefaults.standard]
        for group in ["group.com.otpauthenticator", "group.com.otpeek"] {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil {
                candidates.append(UserDefaults(suiteName: group))
            }
        }
        return candidates.compactMap { $0 }.first {
            $0.object(forKey: legacyAccountsKey) != nil || $0.object(forKey: legacyFoldersKey) != nil
        }
    }

    private func detectLegacyData() {
        guard !vaultExists, legacySource != nil else { return }
        do {
            let (accounts, folders) = try readLegacyData()
            legacyCount = accounts.count
            hasLegacyData = !accounts.isEmpty || !folders.isEmpty
        } catch {
            hasLegacyData = true
            lastError = describe(error)
        }
    }

    private func readLegacyData() throws -> ([LegacyAccount], [LegacyFolder]) {
        guard let source = legacySource else {
            throw LegacyMigrationError("The legacy account store could not be found.")
        }
        func decode<T: Decodable>(_ key: String, label: String) throws -> [T] {
            guard let value = source.object(forKey: key) else { return [] }
            guard let data = value as? Data,
                  let records = try? JSONDecoder().decode([T].self, from: data) else {
                throw LegacyMigrationError("The legacy \(label) could not be decoded.")
            }
            return records
        }
        return (try decode(legacyAccountsKey, label: "accounts"),
                try decode(legacyFoldersKey, label: "folders"))
    }

    private func migrateLegacyData(
        accounts: [LegacyAccount], folders: [LegacyFolder], into client: OtpClient
    ) throws {
        var folderIDs = Set<String>()
        for (index, legacy) in folders.enumerated() {
            guard !legacy.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  folderIDs.insert(legacy.id).inserted,
                  let sortOrder = Int32(exactly: legacy.sortOrder ?? 0) else {
                throw LegacyMigrationError("Legacy folder \(index + 1) has an invalid ID or sort order.")
            }
            let folder = OtpFolder(
                id: legacy.id, name: legacy.name, icon: legacy.icon, color: legacy.color,
                sortOrder: sortOrder, createdAt: 0, updatedAt: 0, deletedAt: nil
            )
            do { _ = try client.addFolder(folder: folder) }
            catch { throw LegacyMigrationError("Legacy folder \(index + 1) could not be saved.") }
        }

        var accountIDs = Set<String>()
        for (index, legacy) in accounts.enumerated() {
            let label = "Legacy account \(index + 1)"
            let secret = legacy.secretKey.flatMap { $0.isEmpty ? nil : $0 }
                ?? KeychainHelper.shared.loadLegacySecret(forAccountId: legacy.id)
            guard let secret, !secret.isEmpty else {
                throw LegacyMigrationError("\(label) has no readable secret.")
            }
            let type = legacy.type?.uppercased() ?? "TOTP"
            let algorithm = legacy.algorithm?.uppercased() ?? "SHA1"
            guard !legacy.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  accountIDs.insert(legacy.id).inserted,
                  ["TOTP", "HOTP"].contains(type),
                  let hash = ["SHA1": HashAlgorithm.sha1, "SHA256": .sha256, "SHA512": .sha512][algorithm],
                  let digits = UInt32(exactly: legacy.digits ?? 6), (1...9).contains(digits),
                  let period = UInt32(exactly: legacy.period ?? 30), period > 0,
                  let counter = UInt64(exactly: legacy.counter ?? 0),
                  let sortOrder = Int32(exactly: legacy.sortOrder ?? 0) else {
                throw LegacyMigrationError("\(label) has invalid OTP settings or an invalid ID.")
            }
            let account = OtpAccount(
                id: legacy.id, otpType: type == "HOTP" ? .hotp : .totp, secret: secret,
                issuer: legacy.issuer, accountName: legacy.accountName ?? "", algorithm: hash,
                digits: digits, period: period, counter: counter, folderId: legacy.folderId,
                isFavorite: legacy.isFavorite ?? false, sortOrder: sortOrder,
                icon: nil, color: legacy.color, createdAt: 0, updatedAt: 0, deletedAt: nil
            )
            do { _ = try client.addAccount(account: account) }
            catch { throw LegacyMigrationError("\(label) could not be saved. Check the secret and available storage.") }
        }
    }
}

// MARK: - 레거시 디코딩 모델 (v1 UserDefaults 포맷)
// 날짜(createdAt/lastUsedAt)는 마이그레이션에 불필요하므로 무시한다.

private struct LegacyMigrationError: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}

private struct LegacyAccount: Decodable {
    let id: String
    let issuer: String?
    let accountName: String?
    let secretKey: String?
    let type: String?
    let algorithm: String?
    let digits: Int?
    let period: Int?
    let counter: Int64?
    let isFavorite: Bool?
    let sortOrder: Int?
    let color: String?
    let folderId: String?
}

private struct LegacyFolder: Decodable {
    let id: String
    let name: String
    let icon: String?
    let color: String?
    let sortOrder: Int?
}

/// A sentence for the UI. The generated `OtpError.errorDescription` is the enum case
/// itself (for example "<Module>.OtpError.WrongPassword"), so screens must not show
/// `localizedDescription` for core errors. Same wording as Windows `OtpErrorText`.
public func userMessage(for error: Error) -> String {
    guard let otp = error as? OtpError else { return error.localizedDescription }
    switch otp {
    case .InvalidSecret(let msg): return "The setup key is not valid: \(msg)"
    case .InvalidUri(let msg): return "The link is not a valid otpauth:// URI: \(msg)"
    case .InvalidParameter(let msg): return msg
    case .WrongPassword: return "The password is incorrect."
    case .WrongKey:
        return "The vault could not be decrypted with this device's key. It belongs to a different vault or the file is damaged."
    case .Corrupt(let msg): return "The vault file is damaged: \(msg)"
    case .Io(let msg): return "The vault file could not be read or written: \(msg)"
    case .Crypto(let msg): return "Encryption failed: \(msg)"
    case .NotFound: return "The account or folder no longer exists."
    case .NotConfigured: return "WebDAV sync is not set up."
    case .Network(let msg): return "Could not reach the server: \(msg)"
    case .Auth(let msg): return "Sign-in failed: \(msg)"
    case .Conflict: return "The vault on the server kept changing during sync. Try again."
    case .Backend(let msg): return msg
    }
}
