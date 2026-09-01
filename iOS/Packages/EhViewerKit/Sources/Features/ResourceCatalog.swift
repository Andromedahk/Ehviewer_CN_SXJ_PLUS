import Domain
import SwiftUI

/// SF Symbols replacements for the Android drawable/icon vocabulary used by the migrated UI.
/// The Android resource name is retained for traceability when a platform-specific asset is
/// needed later.
public enum AppIcon: String, CaseIterable, Sendable {
    case search
    case home
    case subscriptions
    case popular
    case topLists
    case favorites
    case bookmarks
    case history
    case blacklist
    case filterRules
    case downloads
    case settings
    case clipboard
    case categories
    case tags
    case reader
    case privacy
    case network
    case archive
    case migration

    public var systemName: String {
        switch self {
        case .search: "magnifyingglass"
        case .home: "house"
        case .subscriptions: "dot.radiowaves.left.and.right"
        case .popular: "flame"
        case .topLists: "chart.bar.xaxis"
        case .favorites: "star"
        case .bookmarks: "bookmark"
        case .history: "clock"
        case .blacklist: "person.crop.circle.badge.xmark"
        case .filterRules: "line.3.horizontal.decrease.circle"
        case .downloads: "arrow.down.circle"
        case .settings: "gearshape"
        case .clipboard: "doc.on.clipboard"
        case .categories: "square.grid.2x2"
        case .tags: "tag"
        case .reader: "book.pages"
        case .privacy: "hand.raised"
        case .network: "network"
        case .archive: "archivebox"
        case .migration: "iphone.and.arrow.forward"
        }
    }

    public var androidResourceName: String {
        switch self {
        case .search: "v_magnify_x24"
        case .home: "v_homepage_black_x24"
        case .subscriptions: "ic_baseline_subscriptions_24"
        case .popular: "v_fire_black_x24"
        case .topLists: "v_top_lists_x24"
        case .favorites: "v_heart_x24"
        case .bookmarks: "ic_baseline_bookmarks_24"
        case .history: "v_history_black_x24"
        case .blacklist: "v_alert_red_x48"
        case .filterRules: "ic_baseline_filter_3_24"
        case .downloads: "v_download_x24"
        case .settings: "v_settings_black_x24"
        case .clipboard: "v_copy_x24"
        case .categories: "ic_baseline_filter_none_24"
        case .tags: "big_label"
        case .reader: "v_book_open_x24"
        case .privacy: "ic_baseline_visibility_off_24"
        case .network: "v_info_dark_x24"
        case .archive: "v_archiver_primary_x48"
        case .migration: "v_mobile_hand_left_x24"
        }
    }
}

/// Presentation metadata copied from Android's category colors, with semantic foreground colors
/// selected from the actual luminance so category chips remain readable in both appearances.
public enum GalleryCategoryPresentation {
    public static func localizationKey(for category: GalleryCategory) -> AppLocalizationKey {
        switch category {
        case .misc: .categoryMisc
        case .doujinshi: .categoryDoujinshi
        case .manga: .categoryManga
        case .artistCG: .categoryArtistCG
        case .gameCG: .categoryGameCG
        case .imageSet: .categoryImageSet
        case .cosplay: .categoryCosplay
        case .asianPorn: .categoryAsianPorn
        case .nonH: .categoryNonH
        case .western: .categoryWestern
        }
    }

    public static func title(for value: Int, locale: Locale = .current) -> String {
        guard let category = GalleryCategory(rawValue: value) else {
            return AppLocalization.string(.categoryUnknown, locale: locale)
        }
        return AppLocalization.string(localizationKey(for: category), locale: locale)
    }

    public static func color(for value: Int) -> Color {
        guard let category = GalleryCategory(rawValue: value) else { return .secondary }
        return switch category {
        case .doujinshi: Color(red: 0xF4 / 255, green: 0x43 / 255, blue: 0x36 / 255)
        case .manga: Color(red: 0xFF / 255, green: 0x98 / 255, blue: 0 / 255)
        case .artistCG: Color(red: 0xFB / 255, green: 0xC0 / 255, blue: 0x2D / 255)
        case .gameCG: Color(red: 0x4C / 255, green: 0xAF / 255, blue: 0x50 / 255)
        case .western: Color(red: 0x8B / 255, green: 0xC3 / 255, blue: 0x4A / 255)
        case .nonH: Color(red: 0x21 / 255, green: 0x96 / 255, blue: 0xF3 / 255)
        case .imageSet: Color(red: 0x3F / 255, green: 0x51 / 255, blue: 0xB5 / 255)
        case .cosplay: Color(red: 0x9C / 255, green: 0x27 / 255, blue: 0xB0 / 255)
        case .asianPorn: Color(red: 0x95 / 255, green: 0x75 / 255, blue: 0xCD / 255)
        case .misc: Color(red: 0xF0 / 255, green: 0x62 / 255, blue: 0x92 / 255)
        }
    }

    public static func androidColorHex(for value: Int) -> String? {
        switch GalleryCategory(rawValue: value) {
        case .doujinshi: "#F44336"
        case .manga: "#FF9800"
        case .artistCG: "#FBC02D"
        case .gameCG: "#4CAF50"
        case .western: "#8BC34A"
        case .nonH: "#2196F3"
        case .imageSet: "#3F51B5"
        case .cosplay: "#9C27B0"
        case .asianPorn: "#9575CD"
        case .misc: "#F06292"
        case .none: nil
        }
    }

    public static func foregroundColor(for value: Int) -> Color {
        switch GalleryCategory(rawValue: value) {
        case .artistCG, .western, .asianPorn, .none:
            .black
        default:
            .white
        }
    }

    public static func icon(for category: GalleryCategory) -> AppIcon {
        .categories
    }

    public static func systemImage(for category: GalleryCategory) -> String {
        switch category {
        case .misc: "square.grid.2x2"
        case .doujinshi: "person.2"
        case .manga: "book"
        case .artistCG: "paintpalette"
        case .gameCG: "gamecontroller"
        case .imageSet: "photo.on.rectangle"
        case .cosplay: "person.crop.square"
        case .asianPorn: "globe.asia.australia"
        case .nonH: "nosign"
        case .western: "globe.americas"
        }
    }
}
