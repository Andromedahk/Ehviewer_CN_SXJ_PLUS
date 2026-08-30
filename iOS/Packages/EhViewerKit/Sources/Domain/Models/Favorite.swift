public enum FavoriteScope: String, Codable, CaseIterable, Hashable, Sendable {
    case local
    case cloud
}

/// A favorite record combines the gallery snapshot with its local/cloud placement.
public struct Favorite: Codable, Equatable, Hashable, Sendable {
    public var gallery: Gallery
    public var scope: FavoriteScope
    /// Cloud favorite slots are 0...9. `nil` is used for local favorites.
    public var slot: Int?
    public var name: String?
    /// Android stores this as epoch milliseconds in LOCAL_FAVORITES.
    public var time: Int64?

    public init(
        gallery: Gallery,
        scope: FavoriteScope,
        slot: Int? = nil,
        name: String? = nil,
        time: Int64? = nil
    ) {
        self.gallery = gallery
        self.scope = scope
        self.slot = slot
        self.name = name
        self.time = time
    }

    public var gid: Int64 { gallery.gid }

    public var isFavorited: Bool {
        switch scope {
        case .local:
            true
        case .cloud:
            (slot ?? Gallery.favoriteSlotNotSet) >= 0
        }
    }
}
