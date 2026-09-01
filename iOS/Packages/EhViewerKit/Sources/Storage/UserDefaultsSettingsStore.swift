import Foundation
import Domain

/// Actor-isolated UserDefaults access for ordinary application settings.
public actor UserDefaultsSettingsStore: SettingsStore {
    private let defaults: UserDefaults

    /// Uses the app's standard defaults unless a suite is supplied.
    ///
    /// A suite is useful for extensions and isolated tests. An invalid suite falls back to the
    /// standard defaults, matching UserDefaults' normal application behavior.
    public init(suiteName: String? = nil) {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            defaults = suite
        } else {
            defaults = .standard
        }
    }

    public func bool(forKey key: String, defaultValue: Bool) -> Bool {
        guard defaults.object(forKey: key) != nil else {
            return defaultValue
        }
        return defaults.bool(forKey: key)
    }

    public func integer(forKey key: String, defaultValue: Int) -> Int {
        guard defaults.object(forKey: key) != nil else {
            return defaultValue
        }
        return defaults.integer(forKey: key)
    }

    public func double(forKey key: String, defaultValue: Double) -> Double {
        guard defaults.object(forKey: key) != nil else {
            return defaultValue
        }
        return defaults.double(forKey: key)
    }

    public func string(forKey key: String, defaultValue: String?) -> String? {
        defaults.string(forKey: key) ?? defaultValue
    }

    public func set(_ value: Bool, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    public func set(_ value: Int, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    public func set(_ value: Double, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    public func set(_ value: String?, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    public func removeValue(forKey key: String) {
        defaults.removeObject(forKey: key)
    }

    public func containsValue(forKey key: String) -> Bool {
        defaults.object(forKey: key) != nil
    }

    /// Writes ordinary preferences as a portable property-list. Credentials, cookies and
    /// migration bookkeeping are deliberately excluded.
    public func exportMigrationSnapshot(to destinationURL: URL) throws {
        try UserDefaultsMigration.writeSnapshot(
            from: defaults,
            to: destinationURL
        )
    }

    public func importMigrationSnapshot(from sourceURL: URL) throws {
        try UserDefaultsMigration.applySnapshot(at: sourceURL, to: defaults)
    }
}

/// Short name for callers that do not need to distinguish the implementation from its role.
public typealias UserDefaultsStore = UserDefaultsSettingsStore

public enum UserDefaultsMigration {
    private static let deniedFragments = [
        "cookie", "password", "passwd", "secret", "credential", "authorization", "token"
    ]

    private static let deniedPrefixes = [
        "Apple", "NS", "WebKit", "com.apple.", "lanMigration."
    ]

    public static func writeSnapshot(
        from defaults: UserDefaults = .standard,
        to destinationURL: URL
    ) throws {
        let snapshot = defaults.dictionaryRepresentation().filter { key, value in
            isTransferable(key: key, value: value)
        }
        let data = try PropertyListSerialization.data(
            fromPropertyList: snapshot,
            format: .binary,
            options: 0
        )
        let parent = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: destinationURL, options: .atomic)
    }

    public static func applySnapshot(
        at sourceURL: URL,
        to defaults: UserDefaults = .standard
    ) throws {
        let data = try Data(contentsOf: sourceURL)
        let object = try PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        )
        guard let snapshot = object as? [String: Any] else {
            throw LANMigrationProtocolError.malformedPayload
        }
        for (key, value) in snapshot where isTransferable(key: key, value: value) {
            defaults.set(value, forKey: key)
        }
    }

    private static func isTransferable(key: String, value: Any) -> Bool {
        let lowered = key.lowercased()
        guard !deniedPrefixes.contains(where: { key.hasPrefix($0) }),
              !deniedFragments.contains(where: lowered.contains) else { return false }
        return PropertyListSerialization.propertyList(value, isValidFor: .binary)
    }
}
