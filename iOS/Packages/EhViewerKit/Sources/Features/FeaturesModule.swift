import Domain
import DownloadCore
import ReaderCore

public enum FeaturesModule {
    public static let name = "Features"
    public static let plannedAreas = [
        "Auth",
        "GalleryList",
        "Search",
        "Tags",
        "Library",
        "Filters",
        "Comments",
        "Reader",
        "Downloads",
        "Settings",
        "Maintenance"
    ]

    public static let implementedShellAreas = [
        "AuthRouting",
        "MainNavigation",
        "Theme",
        "GalleryCollection",
        "GalleryBrowsing",
        "TopLists",
        "SearchForm",
        "SearchSuggestions",
        "ImageSearch",
        "SearchSessionRestore",
        "GalleryServerInteraction",
        "RemoteFavorite",
        "Comments",
        "MyTags",
        "TorrentAndArchive",
        "SavedSearches",
        "TagSelector",
        "LocalLibrary",
        "FilterRules",
        "CommentBlacklist",
        "ErrorPresentation",
        "ExternalEntryRouting",
        "ClipboardEntry",
        "ArchiveImport",
        "BackgroundDownloads",
        "UIKitReader",
        "ReaderSystemControls",
        "SettingsForms",
        "ReaderSettings",
        "DownloadSettings",
        "NetworkSettings",
        "Diagnostics",
        "About",
        "VersionChecking"
    ]
}

/// UI-facing boundary for long-lived feature coordinators.
public struct FeatureRuntime: Sendable {
    public let downloadSink: any DownloadIntentSink

    public init(downloadSink: any DownloadIntentSink) {
        self.downloadSink = downloadSink
    }
}
