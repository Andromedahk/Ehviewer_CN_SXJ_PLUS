/// The biometric mechanism exposed by the host application.
///
/// Domain and feature code do not depend on LocalAuthentication directly. This keeps the
/// privacy flow testable and lets the app target choose the platform implementation.
public enum BiometricType: String, Codable, Equatable, Sendable {
    case faceID
    case touchID
    case none

    public var title: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .none: "生物识别"
        }
    }
}

public protocol BiometricAuthenticating: Sendable {
    func availableBiometry() async -> BiometricType
    func authenticate(reason: String) async -> Bool
}
