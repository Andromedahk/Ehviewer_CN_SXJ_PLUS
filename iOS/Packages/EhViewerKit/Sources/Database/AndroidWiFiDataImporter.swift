import Domain
import Foundation

/// Imports the four JSON DataHand payloads emitted by the Android Wi-Fi server. Directory binary
/// frames are handled by Storage because their files must remain in the verified inbox first.
public actor AndroidWiFiDataImporter {
    private let database: DatabaseWriter

    public init(database: DatabaseWriter) {
        self.database = database
    }

    public func importFrame(dataType: UInt16, payload: Data) async throws {
        guard let root = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let data = root["data"] as? [String: Any] else {
            throw DatabaseError.invalidRecord("Android Wi-Fi DataHand is malformed")
        }
        switch dataType {
        case 1_001:
            let values = try Self.objectArray(data["quick_search"]).map(Self.savedSearch)
            try await database.withTransaction { writer in
                let existing = Dictionary(uniqueKeysWithValues: try writer.savedSearches().compactMap {
                    search in search.name.map { ($0.lowercased(), search.id) }
                })
                for var value in values {
                    if let name = value.name?.lowercased(), let id = existing[name] ?? nil {
                        value.id = id
                    }
                    _ = try writer.upsertSavedSearch(value)
                }
            }
        case 1_002:
            let values = try Self.objectArray(data["download_info"]).map(Self.download)
            try await database.withTransaction { writer in
                for value in values { try writer.upsertDownload(value) }
            }
        case 1_003:
            let labels = (data["download_label"] as? [Any])?.compactMap { $0 as? String } ?? []
            let now = Int64(Date().timeIntervalSince1970 * 1_000)
            try await database.withTransaction { writer in
                var existing = Set(try writer.downloadLabels().map { $0.label.lowercased() })
                for (offset, label) in labels.enumerated() {
                    let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !normalized.isEmpty,
                          existing.insert(normalized.lowercased()).inserted else { continue }
                    _ = try writer.addDownloadLabel(normalized, time: now + Int64(offset))
                }
            }
        case 1_004:
            let galleries = try Self.objectArray(data["favorite_info"]).map(Self.gallery)
            let now = Int64(Date().timeIntervalSince1970 * 1_000)
            try await database.withTransaction { writer in
                for (offset, gallery) in galleries.enumerated() {
                    try writer.upsertLocalFavorite(LocalFavoriteRecord(
                        gallery: gallery,
                        time: now + Int64(offset)
                    ))
                }
            }
        default:
            throw DatabaseError.invalidRecord("Unsupported Android Wi-Fi data type \(dataType)")
        }
    }

    private static func objectArray(_ value: Any?) throws -> [[String: Any]] {
        guard let array = value as? [Any] else {
            throw DatabaseError.invalidRecord("Android Wi-Fi array is missing")
        }
        return try array.map {
            guard let object = $0 as? [String: Any] else {
                throw DatabaseError.invalidRecord("Android Wi-Fi row is malformed")
            }
            return object
        }
    }

    private static func gallery(_ object: [String: Any]) -> Gallery {
        var value = Gallery(gid: int64(object["gid"], default: -1))
        value.token = object["token"] as? String
        value.title = object["title"] as? String
        value.titleJpn = object["titleJpn"] as? String
        value.thumb = object["thumb"] as? String
        value.category = int(object["category"])
        value.posted = object["posted"] as? String
        value.uploader = object["uploader"] as? String
        value.rating = double(object["rating"])
        value.rated = bool(object["rated"])
        value.simpleTags = strings(object["simpleTags"])
        value.pages = int(object["pages"])
        value.thumbWidth = int(object["thumbWidth"])
        value.thumbHeight = int(object["thumbHeight"])
        value.spanSize = int(object["spanSize"])
        value.spanIndex = int(object["spanIndex"])
        value.spanGroupIndex = int(object["spanGroupIndex"])
        let directTagList = strings(object["tgList"]) ?? []
        value.tgList = !directTagList.isEmpty
            ? directTagList
            : (object["tgList"] as? [Any])?.compactMap { strings($0) }.flatMap { $0 }
        // Android's Wi-Fi JSON wraps tgList in one extra array. DOWNLOADS persists SIMPLE_TAGS,
        // so retain those legacy tags there when the sender did not provide simpleTags as well.
        if value.simpleTags == nil, let tags = value.tgList, !tags.isEmpty {
            value.simpleTags = tags
        }
        value.simpleLanguage = object["simpleLanguage"] as? String
        value.favoriteSlot = int(
            object["favoriteSlot"],
            default: Gallery.favoriteSlotNotSet
        )
        value.favoriteName = object["favoriteName"] as? String
        return value
    }

    private static func savedSearch(_ object: [String: Any]) -> SavedSearchRecord {
        SavedSearchRecord(
            name: object["name"] as? String,
            mode: int(object["mode"]),
            category: int(object["category"]),
            keyword: object["keyword"] as? String,
            advancedSearch: int(object["advanceSearch"]),
            minimumRating: int(object["minRating"]),
            pageFrom: int(object["pageFrom"], default: -1),
            pageTo: int(object["pageTo"], default: -1),
            time: int64(object["time"])
        )
    }

    private static func download(_ object: [String: Any]) -> DownloadInfo {
        var value = DownloadInfo(gallery: gallery(object))
        value.finished = int(object["finished"])
        value.legacy = int(object["legacy"])
        value.label = object["label"] as? String
        value.downloaded = int(object["downloaded"])
        value.remaining = int64(object["remaining"])
        value.speed = int64(object["speed"])
        value.state = DownloadInfo.State(rawValue: int(object["state"]))
        value.time = int64(object["time"])
        value.total = int(object["total"])
        value.archiveUri = object["archiveUri"] as? String
        return value
    }

    private static func int(_ value: Any?, default defaultValue: Int = 0) -> Int {
        (value as? NSNumber)?.intValue ?? defaultValue
    }

    private static func int64(_ value: Any?, default defaultValue: Int64 = 0) -> Int64 {
        (value as? NSNumber)?.int64Value ?? defaultValue
    }

    private static func double(_ value: Any?, default defaultValue: Double = 0) -> Double {
        (value as? NSNumber)?.doubleValue ?? defaultValue
    }

    private static func bool(_ value: Any?, default defaultValue: Bool = false) -> Bool {
        (value as? NSNumber)?.boolValue ?? defaultValue
    }

    private static func strings(_ value: Any?) -> [String]? {
        guard let array = value as? [Any] else { return nil }
        return array.compactMap { $0 as? String }
    }
}
