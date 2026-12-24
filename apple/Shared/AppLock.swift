import Foundation
import SwiftUI
import LocalAuthentication
#if os(macOS)
import AppKit
import Combine
#endif

/// App-level biometric lock (Touch ID / Face ID, with device-password fallback)
/// plus auto-lock after a period in the background. This gates the UI; the vault
/// itself is still key-wrapped at rest by the OS keystore.
@MainActor
public final class AppLock: ObservableObject {

    public static let enabledKey = "biometricLockEnabled"
    public static let timeoutKey = "autoLockMinutes"   // 0 = immediately

    /// True while the UI should be hidden behind the lock screen.
    @Published public private(set) var isLocked: Bool {
        didSet {
            if isLocked && !oldValue { lockGeneration &+= 1 }
        }
    }
    private(set) var lockGeneration: UInt64 = 0
    /// A transient auth error to surface on the lock screen.
    @Published public var authError: String?

    private var backgroundedAt: Date?
    private var isAuthenticating = false
    #if os(macOS)
    private var autoLock: Task<Void, Never>?
    /// False while the app is active or its menu bar popover is open.
    private var isInBackground = true
    private var lifecycleObservers: Set<AnyCancellable> = []
    #endif

    public var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    private var autoLockMinutes: Int {
        UserDefaults.standard.object(forKey: Self.timeoutKey) as? Int ?? 5
    }

    public init() {
        // Start locked when the feature is on, so a launch always requires auth.
        isLocked = UserDefaults.standard.bool(forKey: Self.enabledKey)
        #if os(macOS)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.didResignActive() } }
            .store(in: &lifecycleObservers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.didBecomeActive() } }
            .store(in: &lifecycleObservers)
        #endif
    }

    /// Whether the device can actually do biometric/owner auth right now.
    public static func biometryAvailable() -> Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// Prompt for biometric (or device password) authentication.
    public func authenticate() {
        guard isLocked, !isAuthenticating else { return }
        let context = LAContext()
        context.localizedFallbackTitle = "Enter Password"
        var error: NSError?

        // Probe biometrics explicitly: `.deviceOwnerAuthentication` silently falls
        // back to the passcode when Face ID is unavailable, so surface WHY on the
        // lock screen (e.g. per-app Face ID permission denied, not enrolled, …).
        var bioError: NSError?
        let canBio = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &bioError)
        #if DEBUG
        print("[AppLock] biometry probe: canBio=\(canBio) type=\(context.biometryType.rawValue) " +
              "error=\((bioError as? LAError).map { "LAError \($0.code.rawValue) \($0.localizedDescription)" } ?? "none")")
        #endif
        if !canBio {
            let detail = (bioError as? LAError).map { "LAError \($0.code.rawValue): \($0.localizedDescription)" }
                ?? bioError?.localizedDescription
                ?? "unknown"
            authError = "Biometrics unavailable — \(detail) (biometryType=\(context.biometryType.rawValue))"
        }

        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            if (error as? LAError)?.code == .passcodeNotSet {
                authError = "Set a device passcode in system settings, then try unlocking again."
            } else {
                authError = error?.localizedDescription ?? "Device authentication is unavailable."
            }
            return
        }

        isAuthenticating = true
        // Biometrics-first, two-step: the combined `.deviceOwnerAuthentication`
        // policy sometimes skips straight to the passcode sheet; evaluating the
        // biometrics-only policy first guarantees the Face ID / Touch ID prompt,
        // and we chain to the passcode policy on fallback or biometric failure.
        let policy: LAPolicy = canBio ? .deviceOwnerAuthenticationWithBiometrics
                                      : .deviceOwnerAuthentication
        context.evaluatePolicy(policy, localizedReason: "Unlock OTPeek") { [weak self] success, err in
            Task { @MainActor in
                guard let self else { return }
                #if DEBUG
                print("[AppLock] evaluate(\(policy == .deviceOwnerAuthenticationWithBiometrics ? "bio" : "combined")) " +
                      "success=\(success) error=\((err as? LAError).map { "LAError \($0.code.rawValue) \($0.localizedDescription)" } ?? String(describing: err))")
                #endif
                if success {
                    self.isAuthenticating = false
                    self.didAuthenticate()
                    return
                }
                let laCode = (err as? LAError)?.code
                if laCode == .userCancel {
                    self.isAuthenticating = false
                    return
                }
                // Face ID failed / user tapped the fallback → offer the passcode.
                if policy == .deviceOwnerAuthenticationWithBiometrics {
                    let passcode = LAContext()
                    passcode.evaluatePolicy(.deviceOwnerAuthentication,
                                            localizedReason: "Unlock OTPeek") { ok, err2 in
                        Task { @MainActor in
                            self.isAuthenticating = false
                            #if DEBUG
                            print("[AppLock] evaluate(passcode) success=\(ok) " +
                                  "error=\((err2 as? LAError).map { "LAError \($0.code.rawValue) \($0.localizedDescription)" } ?? String(describing: err2))")
                            #endif
                            if ok {
                                self.didAuthenticate()
                            } else if let e = err2 as? LAError, e.code != .userCancel {
                                self.authError = e.localizedDescription
                            }
                        }
                    }
                } else {
                    self.isAuthenticating = false
                    self.authError = err?.localizedDescription
                }
            }
        }
    }

    private func didAuthenticate() {
        authError = nil
        isLocked = false
        // The time away before this unlock must not lock the app again.
        backgroundedAt = nil
        #if os(macOS)
        // The user can switch away while the prompt is open. The prompt itself also takes the
        // focus for a moment, so leave time for the app to become active again.
        if isEnabled && isInBackground && !NSApp.isActive { scheduleAutoLock(after: max(autoLockMinutes * 60, 5)) }
        #endif
    }

    #if os(macOS)
    /// The window stays visible behind other apps, so do not wait for the next activation.
    private func scheduleAutoLock(after seconds: Int) {
        autoLock?.cancel()
        autoLock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.isEnabled,
                  self.isInBackground, !NSApp.isActive else { return }
            self.isLocked = true
        }
    }
    #endif

    /// Lock immediately (e.g. from a menu action). Works even when the biometric
    /// toggle is off — unlocking then falls back to the device password.
    public func lockNow() {
        isLocked = true
    }

    /// Re-lock when the feature is toggled on in settings.
    public func settingsChanged() {
        if isEnabled { isLocked = true } else { isLocked = false }
    }

    // MARK: - Auto-lock lifecycle

    public func didResignActive() {
        #if os(macOS)
        isInBackground = true
        #endif
        guard isEnabled, !isLocked, backgroundedAt == nil else { return }
        backgroundedAt = Date()
        #if os(macOS)
        scheduleAutoLock(after: autoLockMinutes * 60)
        #endif
    }

    public func didBecomeActive() {
        #if os(macOS)
        isInBackground = false
        autoLock?.cancel()
        #endif
        guard isEnabled, let since = backgroundedAt else { return }
        backgroundedAt = nil
        if Date().timeIntervalSince(since) >= Double(autoLockMinutes) * 60 {
            isLocked = true
        }
    }
}
