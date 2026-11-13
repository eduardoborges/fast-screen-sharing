import SwiftUI
import UIKit

extension View {
    /// Shows the lock screen above the whole app while it is locked.
    func lockScreen(for lock: AppLock) -> some View {
        modifier(LockWindowPresenter(lock: lock))
    }
}

/// The lock screen gets its own window. A view overlay would sit under sheets and leave the
/// keyboard with the session.
private struct LockWindowPresenter: ViewModifier {
    let lock: AppLock
    @State private var window: UIWindow?

    func body(content: Content) -> some View {
        content.onChange(of: lock.isLocked, initial: true) { _, isLocked in
            if isLocked {
                show()
            } else {
                hide()
            }
        }
    }

    private func show() {
        guard window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            DispatchQueue.main.async(execute: show)
            return
        }
        // VoiceOver would still read the windows underneath.
        scene.windows.forEach { $0.accessibilityElementsHidden = true }

        let host = UIHostingController(rootView: LockScreen().environment(lock))
        host.view.backgroundColor = .clear
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
    }

    private func hide() {
        guard let window else { return }
        self.window = nil
        let others = window.windowScene?.windows.filter { $0 !== window } ?? []
        others.forEach { $0.accessibilityElementsHidden = false }
        others.first?.makeKey()
        UIView.animate(withDuration: 0.25) {
            window.alpha = 0
        } completion: { _ in
            window.isHidden = true
        }
    }
}
