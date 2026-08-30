import Domain
import Foundation
import Security

/// Keychain-backed storage for the sensitive values documented by the iOS migration baseline.
///
/// Each item is a generic password scoped to the configured service. Values use
/// `AfterFirstUnlockThisDeviceOnly`: background work can use credentials after the first device
/// unlock, while the items are not migrated to another device through a backup or iCloud sync.
public actor KeychainStore: SecureStore {
    private static let defaultService =
        "\(Bundle.main.bundleIdentifier ?? "org.ehviewer.ios").secure-storage"

    private let service: String
    private let accessGroup: String?

    public init(
        service: String? = nil,
        accessGroup: String? = nil
    ) {
        self.service = service ?? Self.defaultService
        self.accessGroup = accessGroup
    }

    public func string(for key: SecureStorageKey) throws -> String? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else {
            return nil
        }
        guard status == errSecSuccess else {
            throw keychainError
        }
        guard let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw keychainError
        }
        return value
    }

    public func set(_ value: String, for key: SecureStorageKey) throws {
        var query = baseQuery(for: key)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(query as CFDictionary, nil)
        guard addStatus != errSecDuplicateItem else {
            let attributes: [String: Any] = [
                kSecValueData as String: Data(value.utf8)
            ]
            let updateStatus = SecItemUpdate(
                baseQuery(for: key) as CFDictionary,
                attributes as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw keychainError
            }
            return
        }
        guard addStatus == errSecSuccess else {
            throw keychainError
        }
    }

    public func removeValue(for key: SecureStorageKey) throws {
        let status = SecItemDelete(baseQuery(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw keychainError
        }
    }

    public func containsValue(for key: SecureStorageKey) throws -> Bool {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        guard status != errSecItemNotFound else {
            return false
        }
        guard status == errSecSuccess else {
            throw keychainError
        }
        return true
    }

    private var keychainError: AppError {
        .permission(.keychain)
    }

    private func baseQuery(for key: SecureStorageKey) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: key)
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private func account(for key: SecureStorageKey) -> String {
        switch key {
        case let .cookie(domain, name):
            return "cookie.\(encodeAccountPart(domain)).\(encodeAccountPart(name))"
        case let .smbPassword(profileID):
            return "smb-password.\(encodeAccountPart(profileID))"
        case let .sensitive(name):
            return "sensitive.\(encodeAccountPart(name))"
        }
    }

    private func encodeAccountPart(_ value: String) -> String {
        Data(value.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
