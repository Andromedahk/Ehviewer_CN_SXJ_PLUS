import Foundation

/// The bundled seed and update metadata migrated from Android's EhTagDatabase.
///
/// The full Android database is intentionally not copied into source control: Android validates
/// and refreshes it from the published SHA-1 pair. iOS ships the same safe seed for offline use,
/// while the source metadata remains available to a future background updater.
public struct TagTranslationCatalog: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let localeIdentifier: String
    public let source: URL?
    public let sourceSha1: URL?
    public let namespaceTranslations: [String: String]
    public let translations: [String: String]

    public init(
        schemaVersion: Int = 1,
        localeIdentifier: String,
        source: URL? = nil,
        sourceSha1: URL? = nil,
        namespaceTranslations: [String: String],
        translations: [String: String]
    ) {
        self.schemaVersion = schemaVersion
        self.localeIdentifier = localeIdentifier
        self.source = source
        self.sourceSha1 = sourceSha1
        self.namespaceTranslations = namespaceTranslations
        self.translations = translations
    }

    public static let bundled: TagTranslationCatalog = loadBundled()

    public func namespaceTitle(_ namespace: String?) -> String? {
        guard let namespace else { return nil }
        let normalized = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return namespaceTranslations[normalized]
    }

    public func translation(namespace: String?, tag: String) -> String? {
        let normalizedTag = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key: String
        if normalizedTag.contains(":") {
            key = normalizedTag
        } else if let namespace, !namespace.isEmpty {
            key = namespace.lowercased() + ":" + normalizedTag
        } else {
            key = normalizedTag
        }
        return translations[key] ?? translations[normalizedTag]
    }

    private static func loadBundled() -> TagTranslationCatalog {
        let url = Bundle.module.url(
            forResource: "tag-translations-zh-Hans",
            withExtension: "json"
        ) ?? Bundle.module.url(
            forResource: "tag-translations-zh-Hans",
            withExtension: "json",
            subdirectory: "TagTranslations"
        )
        guard let url,
              let data = try? Data(contentsOf: url),
        let catalog = try? JSONDecoder().decode(TagTranslationCatalog.self, from: data) else {
            return TagTranslationCatalog(
                localeIdentifier: "zh-Hans",
                namespaceTranslations: [:],
                translations: [:]
            )
        }
        return catalog
    }
}
