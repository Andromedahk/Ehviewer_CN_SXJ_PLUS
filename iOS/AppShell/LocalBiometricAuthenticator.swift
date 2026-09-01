@preconcurrency import LocalAuthentication
import Domain

/// iOS implementation of the platform-neutral biometric port.
///
/// A fresh LAContext is used for every operation because contexts are single-use from the
/// feature's perspective and must not be retained across a background/foreground transition.
final class LocalBiometricAuthenticator: BiometricAuthenticating, @unchecked Sendable {
    func availableBiometry() async -> BiometricType {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        ) else {
            return .none
        }

        switch context.biometryType {
        case .faceID:
            return .faceID
        case .touchID:
            return .touchID
        case .none:
            return .none
        case .opticID:
            return .none
        @unknown default:
            return .none
        }
    }

    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        context.localizedFallbackTitle = "使用设备密码"

        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            ) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}
