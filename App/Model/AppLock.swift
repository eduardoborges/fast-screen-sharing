import LocalAuthentication
import Observation
import SwiftUI

/// Optional Face ID / Touch ID gate over the app.
@Observable
final class AppLock {
    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.key) }
    }
    private(set) var isLocked: Bool
    private static let key = "appLockEnabled"

    init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.key)
        isEnabled = enabled
        isLocked = enabled
    }

    var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return String(localized: "Passcode")
        }
    }

    /// False on a device without a passcode, where there is nothing to unlock with.
    var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    func lock() {
        if isEnabled { isLocked = true }
    }

    func unlock() async {
        guard isLocked else { return }
        guard isAvailable else {
            isLocked = false
            return
        }
        let context = LAContext()
        let reason = String(localized: "Unlock your saved computers.")
        if (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true {
            isLocked = false
        }
    }
}
