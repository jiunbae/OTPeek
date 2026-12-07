import Foundation
import Security

/// Keychain 헬퍼 — VMK(Vault Master Key)와 WebDAV 연결 정보를 저장한다.
/// 계정 비밀키는 모두 코어의 암호화 볼트 파일 안에 있으므로 Keychain 에 없다.
///
/// - account: "vmk"
/// - access group: 위젯과 공유되는 App Group (기존 entitlements 와 동일)
/// - accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
public final class KeychainHelper {

    public static let shared = KeychainHelper()

    private let service = "com.otpeek"
    private let accessGroup = "group.com.otpeek.app"
    private let vmkAccount = "vmk"
    private let webDAVAccount = "webdav-configuration"
    // 마이그레이션 시 기존 계정 비밀키를 읽기 위한 legacy 키 접두사
    private let legacySecretPrefix = "secret_"

    private init() {}

    // MARK: - VMK

    /// VMK 저장 (기존 값 교체)
    @discardableResult
    public func saveVMK(_ vmk: Data) -> Bool {
        save(vmk, account: vmkAccount)
    }

    func saveWebDAVConfiguration(_ configuration: WebDAVConfiguration) -> Bool {
        guard let data = try? JSONEncoder().encode(configuration) else { return false }
        return save(data, account: webDAVAccount)
    }

    func loadWebDAVConfiguration() -> WebDAVConfiguration? {
        load(account: webDAVAccount).flatMap { try? JSONDecoder().decode(WebDAVConfiguration.self, from: $0) }
    }

    @discardableResult
    func deleteWebDAVConfiguration() -> Bool {
        delete(webDAVAccount)
    }

    private func save(_ data: Data, account: String) -> Bool {
        let query = itemQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        let item = query.merging(attributes) { _, new in new }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// VMK 조회
    public func loadVMK() -> Data? {
        return load(account: vmkAccount)
    }

    /// VMK 삭제 (로그아웃/재부트스트랩 시)
    @discardableResult
    public func deleteVMK() -> Bool {
        return delete(vmkAccount)
    }

    // MARK: - Legacy secret 읽기 (마이그레이션 전용)

    /// 기존 v1 앱이 "secret_<id>" 로 저장한 비밀키를 읽는다.
    public func loadLegacySecret(forAccountId id: String) -> String? {
        let account = legacySecretPrefix + id
        if let data = load(account: account),
           let secret = String(data: data, encoding: .utf8), !secret.isEmpty {
            return secret
        }
        return load(account: account, service: "com.otpauthenticator", accessGroup: nil)
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    /// 마이그레이션 완료 후 legacy 비밀키 정리
    @discardableResult
    public func deleteLegacySecret(forAccountId id: String) -> Bool {
        return delete(legacySecretPrefix + id)
    }

    // MARK: - Private

    /// The item's identity in the keychain the widget can read.
    ///
    /// On macOS a SecItem query without `kSecUseDataProtectionKeychain` goes to the
    /// login keychain, whose items only the creating app reads without a prompt: the
    /// widget extension asked for the login password on every refresh. The data
    /// protection keychain shares items through keychain-access-groups instead. The
    /// group is left unset so the first entry of that entitlement
    /// (`<team>.group.com.otpeek.app`, held by both app and widget) is used.
    private func itemQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #else
        query[kSecAttrAccessGroup as String] = accessGroup
        #endif
        return query
    }

    private func load(account: String) -> Data? {
        var query = itemQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            return result as? Data
        }
        #if os(macOS)
        // Only a definite miss means the item may still be in the login keychain.
        return status == errSecItemNotFound ? migrateFromLoginKeychain(account) : nil
        #else
        return nil
        #endif
    }

    /// Reads an item outside the shared keychain (v1 legacy secrets).
    private func load(account: String, service: String, accessGroup: String?) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess ? (result as? Data) : nil
    }

    @discardableResult
    private func delete(_ account: String) -> Bool {
        let status = SecItemDelete(itemQuery(account: account) as CFDictionary)
        #if os(macOS)
        // Without kSecUseDataProtectionKeychain a delete reaches both keychains,
        // which is what removing the item should do anyway.
        if !Self.isAppExtension {
            let anyKeychain: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(anyKeychain as CFDictionary)
        }
        #endif
        return status == errSecSuccess || status == errSecItemNotFound
    }

    #if os(macOS)
    /// Builds before 2026-12 stored items in the login keychain. The app copies such
    /// an item into the shared keychain the first time it reads it, then deletes the
    /// old copy. The widget never touches the login keychain, because that is what
    /// raised the password prompt; it shows no codes until the app has run.
    private func migrateFromLoginKeychain(_ account: String) -> Data? {
        guard !Self.isAppExtension else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecReturnPersistentRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let found = result as? [String: Any],
              let data = found[kSecValueData as String] as? Data else {
            return nil
        }
        // A query without kSecUseDataProtectionKeychain can also match the data
        // protection copy, which carries an access group; leave that one alone.
        if let group = found[kSecAttrAccessGroup as String] as? String, !group.isEmpty {
            return data
        }
        // Delete the old copy only once the shared one is written, and only by its
        // persistent reference: a delete by service and account would also remove
        // the copy just written to the data protection keychain.
        if save(data, account: account),
           let reference = found[kSecValuePersistentRef as String] as? Data {
            let old: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecValuePersistentRef as String: reference
            ]
            SecItemDelete(old as CFDictionary)
        }
        return data
    }

    private static let isAppExtension = Bundle.main.bundleURL.pathExtension == "appex"
    #endif
}
