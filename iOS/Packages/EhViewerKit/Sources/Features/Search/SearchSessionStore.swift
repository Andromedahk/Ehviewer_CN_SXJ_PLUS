import Combine
import Domain
import Foundation

public enum SearchSessionOrigin: Codable, Equatable, Sendable {
    case text(SearchQuery)
    case image

    public var title: String {
        switch self {
        case let .text(query):
            let keyword = query.effectiveKeyword
            return keyword.isEmpty ? "上次搜索" : keyword
        case .image:
            return "上次图片搜索"
        }
    }
}

public struct SearchSessionState: Codable, Equatable, Sendable {
    public var origin: SearchSessionOrigin
    public var snapshot: GalleryListSnapshot?

    public init(origin: SearchSessionOrigin, snapshot: GalleryListSnapshot? = nil) {
        self.origin = origin
        self.snapshot = snapshot
    }
}

/// Persists the last search form and list cursor so app recreation can resume without replaying
/// the first page. Image bytes never enter this store.
@MainActor
public final class SearchSessionStore: ObservableObject {
    public static let settingsKey = "search.last-session.v1"

    @Published public private(set) var state: SearchSessionState?
    @Published public private(set) var hasRestored = false

    private let settings: any SettingsStore
    private var persistenceRevision = 0

    public init(settings: any SettingsStore) {
        self.settings = settings
    }

    public func restore() async {
        guard !hasRestored else { return }
        defer { hasRestored = true }
        guard let raw = await settings.string(forKey: Self.settingsKey, defaultValue: nil),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SearchSessionState.self, from: data) else {
            return
        }
        state = decoded
    }

    public func begin(_ origin: SearchSessionOrigin) {
        state = SearchSessionState(origin: origin)
        persist()
    }

    public func update(snapshot: GalleryListSnapshot, for origin: SearchSessionOrigin) {
        guard state?.origin == origin else { return }
        state = SearchSessionState(origin: origin, snapshot: snapshot)
        persist()
    }

    public func clear() {
        persistenceRevision += 1
        state = nil
        let settings = settings
        Task { await settings.removeValue(forKey: Self.settingsKey) }
    }

    public func persistNow() async {
        persistenceRevision += 1
        await write(state)
    }

    private func persist() {
        persistenceRevision += 1
        let revision = persistenceRevision
        let value = state
        Task { @MainActor in
            await Task.yield()
            guard revision == persistenceRevision else { return }
            await write(value)
        }
    }

    private func write(_ value: SearchSessionState?) async {
        guard let value,
              let data = try? JSONEncoder().encode(value),
              let raw = String(data: data, encoding: .utf8) else {
            await settings.removeValue(forKey: Self.settingsKey)
            return
        }
        await settings.set(raw, forKey: Self.settingsKey)
    }
}
