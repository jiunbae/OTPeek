#if os(iOS)
import SwiftUI
import UIKit

/// Covers the app while it is in the background. iOS keeps a picture of the last screen for
/// the app switcher, and it would show codes, or a secret that is being edited. A separate
/// window also covers open sheets and alerts, which a SwiftUI overlay cannot.
@MainActor
final class PrivacyCover {
    static let shared = PrivacyCover()

    private var windows: [ObjectIdentifier: UIWindow] = [:]
    private var observers: [NSObjectProtocol] = []

    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // The picture is taken after this notification returns, so no `queue` or `Task` here.
        observers.append(center.addObserver(
            forName: UIScene.didEnterBackgroundNotification, object: nil, queue: nil
        ) { note in
            guard let scene = note.object as? UIWindowScene else { return }
            MainActor.assumeIsolated { PrivacyCover.shared.cover(scene) }
        })
        observers.append(center.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: nil
        ) { note in
            guard let scene = note.object as? UIWindowScene else { return }
            // Let the auto-lock replace the content first.
            DispatchQueue.main.async { PrivacyCover.shared.uncover(scene) }
        })
        observers.append(center.addObserver(
            forName: UIScene.didDisconnectNotification, object: nil, queue: nil
        ) { note in
            guard let scene = note.object as? UIWindowScene else { return }
            MainActor.assumeIsolated { PrivacyCover.shared.uncover(scene) }
        })
    }

    private func cover(_ scene: UIWindowScene) {
        guard windows[ObjectIdentifier(scene)] == nil else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: PrivacyCoverView())
        // Not `makeKeyAndVisible`: the keyboard and focus stay with the app's own window.
        window.isHidden = false
        window.layoutIfNeeded()
        windows[ObjectIdentifier(scene)] = window
    }

    private func uncover(_ scene: UIWindowScene) {
        // The app can be in the background again by the time this runs.
        guard scene.activationState != .background else { return }
        windows.removeValue(forKey: ObjectIdentifier(scene))?.isHidden = true
    }
}

private struct PrivacyCoverView: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("OTPeek")
                .font(.title2.weight(.semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .accessibilityHidden(true)
    }
}
#endif
