import Combine
import Domain
import Foundation

public extension SearchQuery {
    init(savedSearch: SavedSearchRecord) {
        let selectedCategories: Set<GalleryCategory>
        if savedSearch.category < 0 {
            selectedCategories = Set(GalleryCategory.allCases)
        } else {
            selectedCategories = Set(GalleryCategory.allCases.filter {
                savedSearch.category & $0.rawValue == 0
            })
        }

        self.init(
            keyword: savedSearch.keyword ?? "",
            scope: SearchScope(androidMode: savedSearch.mode) ?? .normal,
            categories: selectedCategories,
            advanced: savedSearch.advancedSearch >= 0
                ? SearchAdvancedOptions(rawValue: savedSearch.advancedSearch)
                : nil,
            minimumRating: (2...5).contains(savedSearch.minimumRating)
                ? savedSearch.minimumRating
                : nil,
            pageFrom: savedSearch.pageFrom > 0 ? savedSearch.pageFrom : nil,
            pageTo: savedSearch.pageTo > 0 ? savedSearch.pageTo : nil
        )
    }

    func savedSearchRecord(name: String, time: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> SavedSearchRecord {
        let category = categoryMask == GalleryCategory.allMask
            ? -1
            : (~categoryMask) & GalleryCategory.allMask
        return SavedSearchRecord(
            name: name,
            mode: scope.androidMode,
            category: category,
            keyword: effectiveKeyword,
            advancedSearch: advanced?.rawValue ?? -1,
            minimumRating: minimumRating ?? -1,
            pageFrom: pageFrom ?? -1,
            pageTo: pageTo ?? -1,
            time: time
        )
    }
}

/// A small, persisted recent-search list. It deliberately uses ordinary settings rather than
/// the database because history is disposable UI state and is not part of the Android schema.
@MainActor
public final class SearchHistoryStore: ObservableObject {
    public static let settingsKey = "search.history"
    public static let defaultLimit = 12

    @Published public private(set) var entries: [String]

    private let settings: any SettingsStore
    private let limit: Int

    public init(
        settings: any SettingsStore,
        initialEntries: [String] = [],
        limit: Int = SearchHistoryStore.defaultLimit
    ) {
        self.settings = settings
        self.limit = max(1, limit)
        entries = Array(initialEntries.prefix(max(1, limit)))
    }

    public func restore() async {
        guard let raw = await settings.string(forKey: Self.settingsKey, defaultValue: nil),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return
        }
        entries = normalized(decoded)
    }

    public func record(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        entries.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame }
        entries.insert(value, at: 0)
        entries = Array(entries.prefix(limit))
        persist()
    }

    public func remove(_ value: String) {
        entries.removeAll { $0 == value }
        persist()
    }

    public func clear() {
        entries.removeAll()
        persist()
    }

    private func normalized(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, seen.insert(value.lowercased()).inserted else { return nil }
            return value
        }.prefix(limit).map { $0 }
    }

    private func persist() {
        let settings = self.settings
        let values = entries
        Task {
            guard let data = try? JSONEncoder().encode(values),
                  let raw = String(data: data, encoding: .utf8) else { return }
            await settings.set(raw, forKey: Self.settingsKey)
        }
    }
}

public enum SearchTagCatalog {
    public static let defaultGroups: [GalleryTagGroup] = [
        GalleryTagGroup(groupName: "语言", tags: ["language:chinese", "language:english", "language:japanese"]),
        GalleryTagGroup(groupName: "女性", tags: ["female:big breasts", "female:cosplay", "female:full color"]),
        GalleryTagGroup(groupName: "男性", tags: ["male:yaoi", "male:muscle", "male:sole male"]),
        GalleryTagGroup(groupName: "类别", tags: ["artistcg", "doujinshi", "manga", "gamecg"]),
        GalleryTagGroup(groupName: "其他", tags: ["mixed:group", "other:original", "reclass:artbook"])
    ]

    public static let localTranslations: [String: String] = {
        var values = TagTranslationCatalog.bundled.translations
        values.merge([
        "language:chinese": "中文",
        "language:english": "英文",
        "language:japanese": "日文",
        "female:big breasts": "巨乳",
        "female:cosplay": "Cosplay",
        "female:full color": "全彩",
        "male:yaoi": "耽美",
        "male:muscle": "肌肉",
        "male:sole male": "单男",
        "artistcg": "画师 CG",
        "doujinshi": "同人志",
        "manga": "漫画",
        "gamecg": "游戏 CG",
        "mixed:group": "群体",
        "other:original": "原创",
        "reclass:artbook": "画集"
        ], uniquingKeysWith: { current, _ in current })
        return values
    }()
}
