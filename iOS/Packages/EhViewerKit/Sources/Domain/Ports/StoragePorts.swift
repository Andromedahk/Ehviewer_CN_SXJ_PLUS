/// The categories of values that are allowed to live in the Keychain.
///
/// Keeping the category in the port prevents callers from accidentally using the secure store
/// as a second general-purpose preferences database. The concrete Keychain account names are an
/// implementation detail of the Storage module.
public enum SecureStorageKey: Hashable, Sendable {
    case cookie(domain: String, name: String)
    case smbPassword(profileID: String)
    case sensitive(name: String)
}

/// The small settings boundary shared by features and the Storage implementation.
///
/// Settings are intentionally limited to the scalar types used by the documented Android
/// preferences. Implementations must persist them in the platform's ordinary preferences store,
/// not in the Keychain.
public protocol SettingsStore: Sendable {
    func bool(forKey key: String, defaultValue: Bool) async -> Bool
    func integer(forKey key: String, defaultValue: Int) async -> Int
    func double(forKey key: String, defaultValue: Double) async -> Double
    func string(forKey key: String, defaultValue: String?) async -> String?

    func set(_ value: Bool, forKey key: String) async
    func set(_ value: Int, forKey key: String) async
    func set(_ value: Double, forKey key: String) async
    func set(_ value: String?, forKey key: String) async

    func removeValue(forKey key: String) async
    func containsValue(forKey key: String) async -> Bool
}

/// The secure-value boundary for cookies, SMB passwords and other sensitive strings.
///
/// Implementations must not log values or fall back to UserDefaults when the secure store fails.
public protocol SecureStore: Sendable {
    func string(for key: SecureStorageKey) async throws -> String?
    func set(_ value: String, for key: SecureStorageKey) async throws
    func removeValue(for key: SecureStorageKey) async throws
    func containsValue(for key: SecureStorageKey) async throws -> Bool
}
