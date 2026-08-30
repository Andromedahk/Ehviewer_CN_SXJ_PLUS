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
}

/// Short name for callers that do not need to distinguish the implementation from its role.
public typealias UserDefaultsStore = UserDefaultsSettingsStore
