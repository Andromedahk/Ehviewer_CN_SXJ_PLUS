import Foundation

public struct GalleryTagTranslator: Sendable {
    private let catalog: TagTranslationCatalog

    public init(catalog: TagTranslationCatalog = .bundled) {
        self.catalog = catalog
    }

    public func namespaceTitle(_ namespace: String?) -> String {
        guard let namespace else { return "标签" }
        let normalized = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return catalog.namespaceTitle(normalized) ?? Self.namespaceTitles[normalized] ?? namespace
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
        return catalog.translation(namespace: namespace, tag: normalizedTag)
            ?? Self.translations[key]
            ?? Self.translations[normalizedTag]
    }

    private static let namespaceTitles: [String: String] = [
        "rows": "行数",
        "artist": "画师",
        "cosplayer": "角色扮演者",
        "character": "角色",
        "female": "女性",
        "group": "团队",
        "language": "语言",
        "male": "男性",
        "misc": "其他",
        "mixed": "混合",
        "other": "其他",
        "parody": "原作",
        "reclass": "重新分类"
    ]

    private static let translations: [String: String] = {
        var values = SearchTagCatalog.localTranslations
        values.merge([
            "language:korean": "韩文",
            "language:spanish": "西班牙文",
            "language:french": "法文",
            "language:german": "德文",
            "language:italian": "意大利文",
            "language:russian": "俄文",
            "language:translated": "已翻译",
            "language:rewrite": "改写",
            "language:speechless": "无文字",
            "parody:original": "原创",
            "misc:full color": "全彩",
            "misc:uncensored": "无修正",
            "female:sole female": "单女"
        ], uniquingKeysWith: { current, _ in current })
        return values
    }()
}
