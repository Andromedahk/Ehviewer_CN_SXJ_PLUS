import Foundation

public struct LocalGalleryTag: Codable, Equatable, Hashable, Sendable {
    public let namespace: String
    public let name: String
    public let qualified: String

    public init?(qualified rawValue: String) {
        let normalized = Self.normalize(rawValue)
        guard !normalized.isEmpty else { return nil }
        if let separator = normalized.firstIndex(of: ":"), separator != normalized.startIndex {
            let valueStart = normalized.index(after: separator)
            let value = String(normalized[valueStart...])
            guard !value.isEmpty else { return nil }
            namespace = String(normalized[..<separator])
            name = value
        } else {
            namespace = ""
            name = normalized
        }
        qualified = normalized
    }

    public static func normalize(_ value: String) -> String {
        let lowered = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let separator = lowered.firstIndex(of: ":") else { return lowered }
        let namespace = lowered[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
        let name = lowered[lowered.index(after: separator)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return namespace.isEmpty ? name : "\(namespace):\(name)"
    }

    public static func normalized(_ values: [String]) -> [LocalGalleryTag] {
        var seen: Set<String> = []
        return values.compactMap { rawValue in
            guard let tag = LocalGalleryTag(qualified: rawValue), seen.insert(tag.qualified).inserted
            else { return nil }
            return tag
        }
    }

    public static func from(gallery: Gallery, groups: [GalleryTagGroup] = []) -> [LocalGalleryTag] {
        var values: [String] = []
        for group in groups {
            let namespace = group.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            values.append(contentsOf: group.tags.map { value in
                value.contains(":") || namespace.isEmpty ? value : "\(namespace):\(value)"
            })
        }
        values.append(contentsOf: gallery.tgList ?? [])
        values.append(contentsOf: gallery.simpleTags ?? [])
        return normalized(values)
    }

    /// Matches Android semantics: two spaces or a newline separate required (AND) terms.
    public static func searchTerms(in query: String, limit: Int = 8) -> [String] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return [] }
        let pattern = #"(?:\s{2,}|\n+)"#
        let ranges = (try? NSRegularExpression(pattern: pattern))?.split(normalized) ?? [normalized]
        var seen: Set<String> = []
        return ranges.compactMap { rawValue -> String? in
            var value = normalize(rawValue)
            if value.hasSuffix("*") {
                value.removeLast()
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !value.isEmpty, seen.insert(value).inserted else { return nil }
            return value
        }.prefix(max(1, limit)).map { $0 }
    }
}

private extension NSRegularExpression {
    func split(_ value: String) -> [String] {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        var result: [String] = []
        var start = value.startIndex
        for match in matches(in: value, range: range) {
            guard let swiftRange = Range(match.range, in: value) else { continue }
            result.append(String(value[start..<swiftRange.lowerBound]))
            start = swiftRange.upperBound
        }
        result.append(String(value[start...]))
        return result
    }
}

public struct LocalGalleryTagSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let gid: Int64
    public let updatedAt: Int64
    public let tags: [LocalGalleryTag]

    public init(gid: Int64, updatedAt: Int64, tags: [LocalGalleryTag]) {
        version = Self.currentVersion
        self.gid = gid
        self.updatedAt = updatedAt
        self.tags = tags
    }
}

public enum LocalTagUpdateMode: Int, Codable, CaseIterable, Sendable {
    case all = 0
    case missingOnly = 1
}

public enum LocalTagUpdateState: Int, Codable, Sendable {
    case running = 1
    case paused = 2
    case failed = 3
    case completed = 4
    case terminated = 5
}

public struct LocalTagUpdateSnapshot: Codable, Equatable, Sendable {
    public let mode: LocalTagUpdateMode
    public let state: LocalTagUpdateState
    public let total: Int
    public let completed: Int
    public let statusTagged: Int
    public let currentGID: Int64?
    public let errorMessage: String?
    public let updatedAt: Int64

    public init(
        mode: LocalTagUpdateMode,
        state: LocalTagUpdateState,
        total: Int,
        completed: Int = 0,
        statusTagged: Int = 0,
        currentGID: Int64? = nil,
        errorMessage: String? = nil,
        updatedAt: Int64
    ) {
        self.mode = mode
        self.state = state
        self.total = total
        self.completed = completed
        self.statusTagged = statusTagged
        self.currentGID = currentGID
        self.errorMessage = errorMessage
        self.updatedAt = updatedAt
    }

    public var fractionCompleted: Double {
        guard total > 0 else { return state == .completed ? 1 : 0 }
        return min(1, max(0, Double(completed) / Double(total)))
    }
}

public struct LocalTagUpdateItem: Codable, Equatable, Sendable {
    public let position: Int
    public let gid: Int64
    public let token: String?

    public init(position: Int, gid: Int64, token: String?) {
        self.position = position
        self.gid = gid
        self.token = token
    }
}

public struct GalleryTagMetadataRequest: Codable, Equatable, Sendable {
    public let gid: Int64
    public let token: String

    public init(gid: Int64, token: String) {
        self.gid = gid
        self.token = token
    }
}

public struct GalleryTagMetadataResult: Codable, Equatable, Sendable {
    public let gid: Int64
    public let tags: [String]
    public let errorMessage: String?

    public init(gid: Int64, tags: [String] = [], errorMessage: String? = nil) {
        self.gid = gid
        self.tags = tags
        self.errorMessage = errorMessage
    }
}
