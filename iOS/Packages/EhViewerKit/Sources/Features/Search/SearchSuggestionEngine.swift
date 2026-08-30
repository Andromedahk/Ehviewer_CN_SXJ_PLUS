import Domain
import Foundation

public enum SearchSuggestionKind: String, Codable, Hashable, Sendable {
    case history
    case tag
}

public struct SearchSuggestion: Identifiable, Equatable, Hashable, Sendable {
    public let kind: SearchSuggestionKind
    public let value: String
    public let detail: String?
    public let replacement: String

    public var id: String { kind.rawValue + ":" + value }

    public init(
        kind: SearchSuggestionKind,
        value: String,
        detail: String? = nil,
        replacement: String
    ) {
        self.kind = kind
        self.value = value
        self.detail = detail
        self.replacement = replacement
    }
}

/// Mirrors Android SearchBar's local suggestion order: recent-prefix matches first, then tags.
public enum SearchSuggestionEngine {
    public static func suggestions(
        for input: String,
        history: [String],
        tagGroups: [GalleryTagGroup],
        translations: [String: String] = SearchTagCatalog.localTranslations,
        limit: Int = 16
    ) -> [SearchSuggestion] {
        let limit = max(0, limit)
        guard limit > 0 else { return [] }
        let normalizedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var values: [SearchSuggestion] = []

        for entry in history where normalizedInput.isEmpty
            || entry.range(
                of: normalizedInput,
                options: [.anchored, .caseInsensitive, .diacriticInsensitive]
            ) != nil {
            guard entry.caseInsensitiveCompare(normalizedInput) != .orderedSame else { continue }
            values.append(SearchSuggestion(
                kind: .history,
                value: entry,
                replacement: entry
            ))
            if values.count == limit { return values }
        }

        let fragment = trailingTagFragment(in: input)
        guard !fragment.isEmpty else { return values }
        let loweredFragment = fragment.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        var seen = Set<String>()
        for tag in tagGroups.flatMap(\.tags) {
            let translation = translations[tag]
            let foldedTag = tag.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            let foldedTranslation = translation?.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            guard foldedTag.contains(loweredFragment)
                    || foldedTranslation?.contains(loweredFragment) == true,
                  seen.insert(tag.lowercased()).inserted else { continue }
            values.append(SearchSuggestion(
                kind: .tag,
                value: tag,
                detail: translation,
                replacement: replacingTrailingFragment(in: input, with: tag)
            ))
            if values.count == limit { break }
        }
        return values
    }

    public static func replacingTrailingFragment(in input: String, with tag: String) -> String {
        let expression = SearchTagSyntax.exactExpression(for: tag)
        guard let boundary = input.lastIndex(where: { $0.isWhitespace }) else {
            return expression
        }
        let prefix = input[...boundary].trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? expression : prefix + "  " + expression
    }

    private static func trailingTagFragment(in input: String) -> String {
        let fragments = input.split(whereSeparator: \.isWhitespace)
        guard let last = fragments.last else { return "" }
        let value = String(last)
        if value.contains(":"), value.contains("$") { return "" }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }
}
