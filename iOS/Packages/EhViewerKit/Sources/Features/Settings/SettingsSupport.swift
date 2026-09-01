import Combine
import Domain
import DownloadCore
import EHNetworking
import Foundation
import ReaderCore

public enum ThumbnailSizeSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case small
    case medium
    case large

    public var title: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

}

public enum ThumbnailResolutionSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case low
    case medium
    case high
    case original

    public var title: String {
        switch self {
        case .low: "低"
        case .medium: "中"
        case .high: "高"
        case .original: "原图"
        }
    }
}

public enum AppLanguageSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case system
    case german = "de"
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case japanese = "ja"
    case korean = "ko"
    case thai = "th"
    case simplifiedChinese = "zh-Hans"
    case hongKongTraditional = "zh-HK"
    case taiwanTraditional = "zh-TW"

    public var title: String {
        switch self {
        case .system: "跟随系统"
        case .german: "Deutsch"
        case .english: "English"
        case .spanish: "Español"
        case .french: "Français"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .thai: "ไทย"
        case .simplifiedChinese: "简体中文"
        case .hongKongTraditional: "繁體中文（香港）"
        case .taiwanTraditional: "繁體中文（台灣）"
        }
    }

    public func localizedTitle(locale: Locale = .current) -> String {
        self == .system ? AppLocalization.string(.themeSystem, locale: locale) : title
    }
}

public enum ReaderRotationSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case system
    case portrait
    case landscape
    case free

    public var title: String {
        switch self {
        case .system: "跟随系统"
        case .portrait: "竖屏"
        case .landscape: "横屏"
        case .free: "不限制"
        }
    }
}

public enum ReaderDirectionSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case leftToRight
    case rightToLeft
    case vertical

    public var title: String {
        switch self {
        case .leftToRight: "从左到右"
        case .rightToLeft: "从右到左"
        case .vertical: "从上到下"
        }
    }
}

public enum ReaderScalingSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case fitWidth
    case fitHeight
    case original
    case smart

    public var title: String {
        switch self {
        case .fitWidth: "适应宽度"
        case .fitHeight: "适应高度"
        case .original: "原始大小"
        case .smart: "智能适配"
        }
    }
}

public enum ReaderStartPositionSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case center

    public var title: String {
        switch self {
        case .topLeft: "左上角"
        case .topRight: "右上角"
        case .bottomLeft: "左下角"
        case .bottomRight: "右下角"
        case .center: "中心"
        }
    }
}

public enum DownloadImageSizeSetting: String, CaseIterable, Codable, Hashable, Sendable {
    case automatic
    case width780
    case width1280
    case width1600
    case width2400

    public var title: String {
        switch self {
        case .automatic: "自动"
        case .width780: "780 px"
        case .width1280: "1280 px"
        case .width1600: "1600 px"
        case .width2400: "2400 px"
        }
    }
}

public enum DownloadTimeoutSetting: Int, CaseIterable, Codable, Hashable, Sendable {
    case unlimited = 0
    case seconds10 = 10
    case seconds30 = 30
    case seconds50 = 50
    case seconds100 = 100
    case seconds200 = 200
    case seconds300 = 300

    public var title: String {
        self == .unlimited ? "无限制" : "\(rawValue) 秒"
    }

    public var seconds: Int? {
        self == .unlimited ? nil : rawValue
    }
}

public enum NetworkTimeoutSetting: Int, CaseIterable, Codable, Hashable, Sendable {
    case unlimited = 0
    case seconds15 = 15
    case seconds30 = 30
    case seconds60 = 60
    case seconds120 = 120
    case seconds300 = 300

    public var title: String {
        self == .unlimited ? "无限制" : "\(rawValue) 秒"
    }

    public var seconds: Int? {
        self == .unlimited ? nil : rawValue
    }
}

public enum NetworkProxyMode: String, CaseIterable, Codable, Hashable, Sendable {
    case system
    case direct
    case http
    case socks5

    public var title: String {
        switch self {
        case .system: "跟随系统"
        case .direct: "直连"
        case .http: "HTTP 代理"
        case .socks5: "SOCKS5 代理"
        }
    }
}

public enum SettingsValidationError: Error, Equatable, Sendable {
    case invalidProxy(NetworkProxyValidationError)
    case invalidHostRules
    case invalidDoH(DoHConfigurationError)
}

public struct EffectiveNetworkConfiguration: Sendable, Equatable {
    public let request: NetworkConfiguration
    public let advanced: AdvancedNetworkConfiguration

    public init(request: NetworkConfiguration, advanced: AdvancedNetworkConfiguration) {
        self.request = request
        self.advanced = advanced
    }
}

public enum AppSettingsKey {
    public static let displayMode = "gallery.display-mode"
    public static let showTitles = "show_title"
    public static let showJapaneseTitles = "show_japanese_title"
    public static let showThumbnails = "show_thumbnails"
    public static let showReadProgress = "show_read_progress"
    public static let showGalleryPages = "show_gallery_pages"
    public static let thumbnailSize = "thumbnail_size"
    public static let thumbnailResolution = "thumbnail_resolution"
    public static let language = "language"

    public static let readerRotation = "reader_rotation"
    public static let readerDirection = "reader_direction"
    public static let readerScaling = "reader_scaling"
    public static let readerStartPosition = "reader_start_position"
    public static let readerWaitSeconds = "reader_wait_seconds"
    public static let readerKeepScreenOn = "reader_keep_screen_on"
    public static let readerShowClock = "reader_show_clock"
    public static let readerShowProgress = "reader_show_progress"
    public static let readerShowBattery = "reader_show_battery"
    public static let readerPageInterval = "reader_page_interval"
    public static let readerUseVolumeKeys = "reader_use_volume_keys"
    public static let readerReverse = "reader_reverse"
    public static let readerFullscreen = "reader_fullscreen"
    public static let readerCustomBrightness = "reader_custom_brightness"
    public static let readerBrightness = "reader_brightness"

    public static let downloadDirectory = "download_location"
    public static let downloadSaveToPhotos = "media_scan"
    public static let downloadConcurrency = "download_thread"
    public static let downloadPreloadPages = "preload_image"
    public static let downloadListPagination = "download_list_pagination"
    public static let downloadImageSize = "image_size"
    public static let downloadOriginalImage = "download_origin_image"
    public static let downloadTimeout = "download_timeout"
    public static let downloadOrderAscending = "download_order_asc"
    public static let downloadSyncWhileReading = "sync_download_while_reading"

    public static let networkTimeout = "network_timeout"
    public static let networkMaximumConnections = "network_max_connections"
    public static let networkWaitsForConnectivity = "network_waits_for_connectivity"
    public static let networkProxyMode = "network_proxy_mode"
    public static let networkProxyHost = "network_proxy_host"
    public static let networkProxyPort = "network_proxy_port"
    public static let networkBuiltInEHentaiHosts = "network_builtin_ehentai_hosts"
    public static let networkBuiltInExHentaiHosts = "network_builtin_exhentai_hosts"
    public static let networkCustomHosts = "network_custom_hosts"
    public static let networkUseDoH = "network_use_doh"
    public static let networkDoHEndpoint = "network_doh_endpoint"
    public static let networkDoHTimeout = "network_doh_timeout"
    public static let networkDomainFronting = "network_domain_fronting"

    public static let privacyAppLockEnabled = "privacy_app_lock_enabled"
    public static let privacyHideAppSwitcherPreview = "privacy_hide_app_switcher_preview"
    public static let privacyScreenCaptureProtection = "privacy_screen_capture_protection"
    public static let analyticsConsent = "analytics_consent"
    public static let diagnosticsSaveParseErrorResponses = "diagnostics_save_parse_error_responses"
}

/// Shared, observable owner for the scalar preferences exposed by the Settings feature.
///
/// It deliberately stops at preference ownership. Reader, download and networking behavior
/// consume the resulting values through their existing core-module boundaries.
@MainActor
public final class AppSettingsStore: ObservableObject {
    @Published public private(set) var displayMode: GalleryDisplayMode = .list
    @Published public private(set) var showTitles = true
    @Published public private(set) var showJapaneseTitles = false
    @Published public private(set) var showThumbnails = true
    @Published public private(set) var showReadProgress = true
    @Published public private(set) var showGalleryPages = true
    @Published public private(set) var thumbnailSize: ThumbnailSizeSetting = .medium
    @Published public private(set) var thumbnailResolution: ThumbnailResolutionSetting = .high
    @Published public private(set) var language: AppLanguageSetting = .system

    @Published public private(set) var readerRotation: ReaderRotationSetting = .system
    @Published public private(set) var readerDirection: ReaderDirectionSetting = .rightToLeft
    @Published public private(set) var readerScaling: ReaderScalingSetting = .smart
    @Published public private(set) var readerStartPosition: ReaderStartPositionSetting = .topRight
    @Published public private(set) var readerWaitSeconds = 0
    @Published public private(set) var readerKeepScreenOn = true
    @Published public private(set) var readerShowClock = false
    @Published public private(set) var readerShowProgress = true
    @Published public private(set) var readerShowBattery = true
    @Published public private(set) var readerPageInterval = 0.0
    @Published public private(set) var readerUseVolumeKeys = false
    @Published public private(set) var readerReverse = false
    @Published public private(set) var readerFullscreen = false
    @Published public private(set) var readerCustomBrightness = false
    @Published public private(set) var readerBrightness = 0.5

    @Published public private(set) var downloadDirectory = "Downloads"
    @Published public private(set) var downloadSaveToPhotos = false
    @Published public private(set) var downloadConcurrency = 3
    @Published public private(set) var downloadPreloadPages = 2
    @Published public private(set) var downloadListPagination = true
    @Published public private(set) var downloadImageSize: DownloadImageSizeSetting = .automatic
    @Published public private(set) var downloadOriginalImage = false
    @Published public private(set) var downloadTimeout: DownloadTimeoutSetting = .seconds30
    @Published public private(set) var downloadOrderAscending = true
    @Published public private(set) var downloadSyncWhileReading = false

    @Published public private(set) var networkTimeout: NetworkTimeoutSetting = .seconds30
    @Published public private(set) var networkMaximumConnections = 6
    @Published public private(set) var networkWaitsForConnectivity = true
    @Published public private(set) var networkProxyMode: NetworkProxyMode = .system
    @Published public private(set) var networkProxyHost = "127.0.0.1"
    @Published public private(set) var networkProxyPort = 8080
    @Published public private(set) var networkBuiltInEHentaiHosts = false
    @Published public private(set) var networkBuiltInExHentaiHosts = false
    @Published public private(set) var networkCustomHosts = ""
    @Published public private(set) var networkUseDoH = false
    @Published public private(set) var networkDoHEndpoint = DoHConfiguration.androidEndpoint
    @Published public private(set) var networkDoHTimeout = 10
    @Published public private(set) var networkDomainFronting = false

    @Published public private(set) var privacyAppLockEnabled = false
    @Published public private(set) var privacyHideAppSwitcherPreview = true
    @Published public private(set) var privacyScreenCaptureProtection = true
    @Published public private(set) var analyticsConsent: AnalyticsConsent = .undecided
    @Published public private(set) var diagnosticsSaveParseErrorResponses = false

    private let settings: any SettingsStore

    public init(settings: any SettingsStore) {
        self.settings = settings
    }

    public var locale: Locale {
        language == .system ? .current : Locale(identifier: language.rawValue)
    }

    public var readerConfiguration: ReaderConfiguration {
        ReaderConfiguration(
            rotation: readerRotation.rawValue,
            direction: readerDirection.rawValue,
            scaling: readerScaling.rawValue,
            startPosition: readerStartPosition.rawValue,
            autoPageWaitSeconds: readerWaitSeconds,
            keepScreenOn: readerKeepScreenOn,
            showsClock: readerShowClock,
            showsProgress: readerShowProgress,
            showsBattery: readerShowBattery,
            pageInterval: readerPageInterval,
            usesVolumeKeys: readerUseVolumeKeys,
            reversesControls: readerReverse,
            fullscreen: readerFullscreen,
            usesCustomBrightness: readerCustomBrightness,
            brightness: readerBrightness
        )
    }

    public var downloadConfiguration: DownloadConfiguration {
        DownloadConfiguration(
            maxConcurrentTasks: downloadConcurrency,
            preloadPageCount: downloadPreloadPages,
            paginatesList: downloadListPagination,
            imageSize: downloadImageSize.rawValue,
            downloadsOriginalImage: downloadOriginalImage,
            timeoutSeconds: downloadTimeout.seconds,
            ordersPagesAscending: downloadOrderAscending,
            synchronizesWhileReading: downloadSyncWhileReading
        )
    }

    public func restore() async {
        displayMode = GalleryDisplayMode(
            rawValue: await settings.string(
                forKey: AppSettingsKey.displayMode,
                defaultValue: GalleryDisplayMode.list.rawValue
            ) ?? GalleryDisplayMode.list.rawValue
        ) ?? .list
        showTitles = await settings.bool(forKey: AppSettingsKey.showTitles, defaultValue: true)
        showJapaneseTitles = await settings.bool(
            forKey: AppSettingsKey.showJapaneseTitles,
            defaultValue: false
        )
        showThumbnails = await settings.bool(
            forKey: AppSettingsKey.showThumbnails,
            defaultValue: true
        )
        showReadProgress = await settings.bool(
            forKey: AppSettingsKey.showReadProgress,
            defaultValue: true
        )
        showGalleryPages = await settings.bool(
            forKey: AppSettingsKey.showGalleryPages,
            defaultValue: true
        )
        thumbnailSize = ThumbnailSizeSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.thumbnailSize,
            defaultValue: ThumbnailSizeSetting.medium.rawValue
        ) ?? "") ?? .medium
        thumbnailResolution = ThumbnailResolutionSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.thumbnailResolution,
            defaultValue: ThumbnailResolutionSetting.high.rawValue
        ) ?? "") ?? .high
        language = AppLanguageSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.language,
            defaultValue: AppLanguageSetting.system.rawValue
        ) ?? "") ?? .system

        readerRotation = ReaderRotationSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.readerRotation,
            defaultValue: ReaderRotationSetting.system.rawValue
        ) ?? "") ?? .system
        readerDirection = ReaderDirectionSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.readerDirection,
            defaultValue: ReaderDirectionSetting.rightToLeft.rawValue
        ) ?? "") ?? .rightToLeft
        readerScaling = ReaderScalingSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.readerScaling,
            defaultValue: ReaderScalingSetting.smart.rawValue
        ) ?? "") ?? .smart
        readerStartPosition = ReaderStartPositionSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.readerStartPosition,
            defaultValue: ReaderStartPositionSetting.topRight.rawValue
        ) ?? "") ?? .topRight
        readerWaitSeconds = await settings.integer(
            forKey: AppSettingsKey.readerWaitSeconds,
            defaultValue: 0
        )
        readerKeepScreenOn = await settings.bool(
            forKey: AppSettingsKey.readerKeepScreenOn,
            defaultValue: true
        )
        readerShowClock = await settings.bool(
            forKey: AppSettingsKey.readerShowClock,
            defaultValue: false
        )
        readerShowProgress = await settings.bool(
            forKey: AppSettingsKey.readerShowProgress,
            defaultValue: true
        )
        readerShowBattery = await settings.bool(
            forKey: AppSettingsKey.readerShowBattery,
            defaultValue: true
        )
        readerPageInterval = await settings.double(
            forKey: AppSettingsKey.readerPageInterval,
            defaultValue: 0
        )
        readerUseVolumeKeys = await settings.bool(
            forKey: AppSettingsKey.readerUseVolumeKeys,
            defaultValue: false
        )
        readerReverse = await settings.bool(
            forKey: AppSettingsKey.readerReverse,
            defaultValue: false
        )
        readerFullscreen = await settings.bool(
            forKey: AppSettingsKey.readerFullscreen,
            defaultValue: false
        )
        readerCustomBrightness = await settings.bool(
            forKey: AppSettingsKey.readerCustomBrightness,
            defaultValue: false
        )
        readerBrightness = await settings.double(
            forKey: AppSettingsKey.readerBrightness,
            defaultValue: 0.5
        )

        downloadDirectory = await settings.string(
            forKey: AppSettingsKey.downloadDirectory,
            defaultValue: "Downloads"
        ) ?? "Downloads"
        downloadSaveToPhotos = await settings.bool(
            forKey: AppSettingsKey.downloadSaveToPhotos,
            defaultValue: false
        )
        downloadConcurrency = await settings.integer(
            forKey: AppSettingsKey.downloadConcurrency,
            defaultValue: 3
        )
        downloadPreloadPages = await settings.integer(
            forKey: AppSettingsKey.downloadPreloadPages,
            defaultValue: 2
        )
        downloadListPagination = await settings.bool(
            forKey: AppSettingsKey.downloadListPagination,
            defaultValue: true
        )
        downloadImageSize = DownloadImageSizeSetting(rawValue: await settings.string(
            forKey: AppSettingsKey.downloadImageSize,
            defaultValue: DownloadImageSizeSetting.automatic.rawValue
        ) ?? "") ?? .automatic
        downloadOriginalImage = await settings.bool(
            forKey: AppSettingsKey.downloadOriginalImage,
            defaultValue: false
        )
        downloadTimeout = DownloadTimeoutSetting(rawValue: await settings.integer(
            forKey: AppSettingsKey.downloadTimeout,
            defaultValue: DownloadTimeoutSetting.seconds30.rawValue
        )) ?? .seconds30
        downloadOrderAscending = await settings.bool(
            forKey: AppSettingsKey.downloadOrderAscending,
            defaultValue: true
        )
        downloadSyncWhileReading = await settings.bool(
            forKey: AppSettingsKey.downloadSyncWhileReading,
            defaultValue: false
        )

        networkTimeout = NetworkTimeoutSetting(rawValue: await settings.integer(
            forKey: AppSettingsKey.networkTimeout,
            defaultValue: NetworkTimeoutSetting.seconds30.rawValue
        )) ?? .seconds30
        networkMaximumConnections = await settings.integer(
            forKey: AppSettingsKey.networkMaximumConnections,
            defaultValue: 6
        )
        networkWaitsForConnectivity = await settings.bool(
            forKey: AppSettingsKey.networkWaitsForConnectivity,
            defaultValue: true
        )
        networkProxyMode = NetworkProxyMode(rawValue: await settings.string(
            forKey: AppSettingsKey.networkProxyMode,
            defaultValue: NetworkProxyMode.system.rawValue
        ) ?? "") ?? .system
        networkProxyHost = await settings.string(
            forKey: AppSettingsKey.networkProxyHost,
            defaultValue: "127.0.0.1"
        ) ?? "127.0.0.1"
        networkProxyPort = await settings.integer(
            forKey: AppSettingsKey.networkProxyPort,
            defaultValue: 8080
        )
        networkBuiltInEHentaiHosts = await settings.bool(
            forKey: AppSettingsKey.networkBuiltInEHentaiHosts,
            defaultValue: false
        )
        networkBuiltInExHentaiHosts = await settings.bool(
            forKey: AppSettingsKey.networkBuiltInExHentaiHosts,
            defaultValue: false
        )
        networkCustomHosts = await settings.string(
            forKey: AppSettingsKey.networkCustomHosts,
            defaultValue: ""
        ) ?? ""
        networkUseDoH = await settings.bool(
            forKey: AppSettingsKey.networkUseDoH,
            defaultValue: false
        )
        networkDoHEndpoint = await settings.string(
            forKey: AppSettingsKey.networkDoHEndpoint,
            defaultValue: DoHConfiguration.androidEndpoint
        ) ?? DoHConfiguration.androidEndpoint
        networkDoHTimeout = await settings.integer(
            forKey: AppSettingsKey.networkDoHTimeout,
            defaultValue: 10
        )
        networkDomainFronting = await settings.bool(
            forKey: AppSettingsKey.networkDomainFronting,
            defaultValue: false
        )

        privacyAppLockEnabled = await settings.bool(
            forKey: AppSettingsKey.privacyAppLockEnabled,
            defaultValue: false
        )
        privacyHideAppSwitcherPreview = await settings.bool(
            forKey: AppSettingsKey.privacyHideAppSwitcherPreview,
            defaultValue: true
        )
        privacyScreenCaptureProtection = await settings.bool(
            forKey: AppSettingsKey.privacyScreenCaptureProtection,
            defaultValue: true
        )
        analyticsConsent = AnalyticsConsent(rawValue: await settings.string(
            forKey: AppSettingsKey.analyticsConsent,
            defaultValue: AnalyticsConsent.undecided.rawValue
        ) ?? "") ?? .undecided
        diagnosticsSaveParseErrorResponses = await settings.bool(
            forKey: AppSettingsKey.diagnosticsSaveParseErrorResponses,
            defaultValue: false
        )
    }

    public func setDisplayMode(_ value: GalleryDisplayMode) {
        displayMode = value
        save(value.rawValue, key: AppSettingsKey.displayMode)
    }

    public func setShowTitles(_ value: Bool) {
        showTitles = value
        save(value, key: AppSettingsKey.showTitles)
    }

    public func setShowJapaneseTitles(_ value: Bool) {
        showJapaneseTitles = value
        save(value, key: AppSettingsKey.showJapaneseTitles)
    }

    public func setShowThumbnails(_ value: Bool) {
        showThumbnails = value
        save(value, key: AppSettingsKey.showThumbnails)
    }

    public func setShowReadProgress(_ value: Bool) {
        showReadProgress = value
        save(value, key: AppSettingsKey.showReadProgress)
    }

    public func setShowGalleryPages(_ value: Bool) {
        showGalleryPages = value
        save(value, key: AppSettingsKey.showGalleryPages)
    }

    public func setThumbnailSize(_ value: ThumbnailSizeSetting) {
        thumbnailSize = value
        save(value.rawValue, key: AppSettingsKey.thumbnailSize)
    }

    public func setThumbnailResolution(_ value: ThumbnailResolutionSetting) {
        thumbnailResolution = value
        save(value.rawValue, key: AppSettingsKey.thumbnailResolution)
    }

    public func setLanguage(_ value: AppLanguageSetting) {
        language = value
        save(value.rawValue, key: AppSettingsKey.language)
    }

    public func setReaderRotation(_ value: ReaderRotationSetting) {
        readerRotation = value
        save(value.rawValue, key: AppSettingsKey.readerRotation)
    }

    public func setReaderDirection(_ value: ReaderDirectionSetting) {
        readerDirection = value
        save(value.rawValue, key: AppSettingsKey.readerDirection)
    }

    public func setReaderScaling(_ value: ReaderScalingSetting) {
        readerScaling = value
        save(value.rawValue, key: AppSettingsKey.readerScaling)
    }

    public func setReaderStartPosition(_ value: ReaderStartPositionSetting) {
        readerStartPosition = value
        save(value.rawValue, key: AppSettingsKey.readerStartPosition)
    }

    public func setReaderWaitSeconds(_ value: Int) {
        readerWaitSeconds = min(max(0, value), 60)
        save(readerWaitSeconds, key: AppSettingsKey.readerWaitSeconds)
    }

    public func setReaderKeepScreenOn(_ value: Bool) {
        readerKeepScreenOn = value
        save(value, key: AppSettingsKey.readerKeepScreenOn)
    }

    public func setReaderShowClock(_ value: Bool) {
        readerShowClock = value
        save(value, key: AppSettingsKey.readerShowClock)
    }

    public func setReaderShowProgress(_ value: Bool) {
        readerShowProgress = value
        save(value, key: AppSettingsKey.readerShowProgress)
    }

    public func setReaderShowBattery(_ value: Bool) {
        readerShowBattery = value
        save(value, key: AppSettingsKey.readerShowBattery)
    }

    public func setReaderPageInterval(_ value: Double) {
        readerPageInterval = min(max(0, value), 5)
        save(readerPageInterval, key: AppSettingsKey.readerPageInterval)
    }

    public func setReaderUseVolumeKeys(_ value: Bool) {
        readerUseVolumeKeys = value
        save(value, key: AppSettingsKey.readerUseVolumeKeys)
    }

    public func setReaderReverse(_ value: Bool) {
        readerReverse = value
        save(value, key: AppSettingsKey.readerReverse)
    }

    public func setReaderFullscreen(_ value: Bool) {
        readerFullscreen = value
        save(value, key: AppSettingsKey.readerFullscreen)
    }

    public func setReaderCustomBrightness(_ value: Bool) {
        readerCustomBrightness = value
        save(value, key: AppSettingsKey.readerCustomBrightness)
    }

    public func setReaderBrightness(_ value: Double) {
        readerBrightness = min(max(0, value), 1)
        save(readerBrightness, key: AppSettingsKey.readerBrightness)
    }

    public func setDownloadDirectory(_ value: String) {
        downloadDirectory = value
        save(value, key: AppSettingsKey.downloadDirectory)
    }

    public func setDownloadSaveToPhotos(_ value: Bool) {
        downloadSaveToPhotos = value
        save(value, key: AppSettingsKey.downloadSaveToPhotos)
    }

    public func setDownloadConcurrency(_ value: Int) {
        downloadConcurrency = min(max(1, value), 7)
        save(downloadConcurrency, key: AppSettingsKey.downloadConcurrency)
    }

    public func setDownloadPreloadPages(_ value: Int) {
        downloadPreloadPages = min(max(0, value), 10)
        save(downloadPreloadPages, key: AppSettingsKey.downloadPreloadPages)
    }

    public func setDownloadListPagination(_ value: Bool) {
        downloadListPagination = value
        save(value, key: AppSettingsKey.downloadListPagination)
    }

    public func setDownloadImageSize(_ value: DownloadImageSizeSetting) {
        downloadImageSize = value
        save(value.rawValue, key: AppSettingsKey.downloadImageSize)
    }

    public func setDownloadOriginalImage(_ value: Bool) {
        downloadOriginalImage = value
        save(value, key: AppSettingsKey.downloadOriginalImage)
    }

    public func setDownloadTimeout(_ value: DownloadTimeoutSetting) {
        downloadTimeout = value
        save(value.rawValue, key: AppSettingsKey.downloadTimeout)
    }

    public func setDownloadOrderAscending(_ value: Bool) {
        downloadOrderAscending = value
        save(value, key: AppSettingsKey.downloadOrderAscending)
    }

    public func setDownloadSyncWhileReading(_ value: Bool) {
        downloadSyncWhileReading = value
        save(value, key: AppSettingsKey.downloadSyncWhileReading)
    }

    public func setNetworkTimeout(_ value: NetworkTimeoutSetting) {
        networkTimeout = value
        save(value.rawValue, key: AppSettingsKey.networkTimeout)
    }

    public func setNetworkMaximumConnections(_ value: Int) {
        networkMaximumConnections = min(max(1, value), 20)
        save(networkMaximumConnections, key: AppSettingsKey.networkMaximumConnections)
    }

    public func setNetworkWaitsForConnectivity(_ value: Bool) {
        networkWaitsForConnectivity = value
        save(value, key: AppSettingsKey.networkWaitsForConnectivity)
    }

    public func setNetworkProxyMode(_ value: NetworkProxyMode) {
        networkProxyMode = value
        save(value.rawValue, key: AppSettingsKey.networkProxyMode)
    }

    public func setNetworkProxyHost(_ value: String) {
        networkProxyHost = value
        save(value, key: AppSettingsKey.networkProxyHost)
    }

    public func setNetworkProxyPort(_ value: Int) {
        networkProxyPort = min(max(0, value), 65_535)
        save(networkProxyPort, key: AppSettingsKey.networkProxyPort)
    }

    public func setNetworkBuiltInEHentaiHosts(_ value: Bool) {
        networkBuiltInEHentaiHosts = value
        save(value, key: AppSettingsKey.networkBuiltInEHentaiHosts)
    }

    public func setNetworkBuiltInExHentaiHosts(_ value: Bool) {
        networkBuiltInExHentaiHosts = value
        save(value, key: AppSettingsKey.networkBuiltInExHentaiHosts)
    }

    public func setNetworkCustomHosts(_ value: String) {
        networkCustomHosts = value
        save(value, key: AppSettingsKey.networkCustomHosts)
    }

    public func setNetworkUseDoH(_ value: Bool) {
        networkUseDoH = value
        save(value, key: AppSettingsKey.networkUseDoH)
    }

    public func setNetworkDoHEndpoint(_ value: String) {
        networkDoHEndpoint = value
        save(value, key: AppSettingsKey.networkDoHEndpoint)
    }

    public func setNetworkDoHTimeout(_ value: Int) {
        networkDoHTimeout = min(max(1, value), 120)
        save(networkDoHTimeout, key: AppSettingsKey.networkDoHTimeout)
    }

    public func setNetworkDomainFronting(_ value: Bool) {
        networkDomainFronting = value
        save(value, key: AppSettingsKey.networkDomainFronting)
    }

    public func setPrivacyAppLockEnabled(_ value: Bool) {
        privacyAppLockEnabled = value
        save(value, key: AppSettingsKey.privacyAppLockEnabled)
    }

    public func setPrivacyHideAppSwitcherPreview(_ value: Bool) {
        privacyHideAppSwitcherPreview = value
        save(value, key: AppSettingsKey.privacyHideAppSwitcherPreview)
    }

    public func setPrivacyScreenCaptureProtection(_ value: Bool) {
        privacyScreenCaptureProtection = value
        save(value, key: AppSettingsKey.privacyScreenCaptureProtection)
    }

    public func setAnalyticsConsent(_ value: AnalyticsConsent) {
        analyticsConsent = value
        save(value.rawValue, key: AppSettingsKey.analyticsConsent)
    }

    public func setDiagnosticsSaveParseErrorResponses(_ value: Bool) {
        diagnosticsSaveParseErrorResponses = value
        save(value, key: AppSettingsKey.diagnosticsSaveParseErrorResponses)
    }

    /// Builds the exact core-module values that the network composition root can consume.
    public func makeNetworkConfiguration() throws -> EffectiveNetworkConfiguration {
        let proxy: NetworkProxyConfiguration
        do {
            switch networkProxyMode {
            case .system:
                proxy = .system
            case .direct:
                proxy = .direct
            case .http:
                proxy = .httpConnect(
                    endpoint: try NetworkProxyEndpoint(
                        host: networkProxyHost,
                        port: networkProxyPort
                    )
                )
            case .socks5:
                proxy = .socks5(
                    endpoint: try NetworkProxyEndpoint(
                        host: networkProxyHost,
                        port: networkProxyPort
                    )
                )
            }
        } catch let error as NetworkProxyValidationError {
            throw SettingsValidationError.invalidProxy(error)
        }

        var customRules: [HostRule] = []
        for rawLine in networkCustomHosts.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !line.isEmpty else { continue }
            let parts = line.split { $0 == " " || $0 == "\t" || $0 == "=" }
            guard parts.count == 2,
                  let address = IPAddress(rawValue: String(parts[1])) else {
                throw SettingsValidationError.invalidHostRules
            }
            do {
                customRules.append(try HostRule(host: String(parts[0]), address: address))
            } catch {
                throw SettingsValidationError.invalidHostRules
            }
        }

        let doh: DoHConfiguration?
        if networkUseDoH {
            do {
                doh = try DoHConfiguration(
                    endpointString: networkDoHEndpoint,
                    timeoutSeconds: networkDoHTimeout
                )
            } catch let error as DoHConfigurationError {
                throw SettingsValidationError.invalidDoH(error)
            }
        } else {
            doh = nil
        }

        let hostResolution: HostResolutionConfiguration
        do {
            hostResolution = try HostResolutionConfiguration(
                customRules: customRules,
                usesBuiltInEHentaiHosts: networkBuiltInEHentaiHosts,
                usesBuiltInExHentaiHosts: networkBuiltInExHentaiHosts,
                dnsOverHTTPS: doh
            )
        } catch {
            throw SettingsValidationError.invalidHostRules
        }

        return EffectiveNetworkConfiguration(
            request: NetworkConfiguration(
                requestTimeoutSeconds: networkTimeout.seconds,
                maximumConnectionsPerHost: networkMaximumConnections,
                waitsForConnectivity: networkWaitsForConnectivity
            ),
            advanced: AdvancedNetworkConfiguration(
                proxy: proxy,
                hostResolution: hostResolution,
                domainFronting: networkDomainFronting ? .enabled : .disabled
            )
        )
    }

    /// Flushes the current snapshot, useful when a host app is moving to the background.
    public func persistNow() async {
        await settings.set(displayMode.rawValue, forKey: AppSettingsKey.displayMode)
        await settings.set(showTitles, forKey: AppSettingsKey.showTitles)
        await settings.set(showJapaneseTitles, forKey: AppSettingsKey.showJapaneseTitles)
        await settings.set(showThumbnails, forKey: AppSettingsKey.showThumbnails)
        await settings.set(showReadProgress, forKey: AppSettingsKey.showReadProgress)
        await settings.set(showGalleryPages, forKey: AppSettingsKey.showGalleryPages)
        await settings.set(thumbnailSize.rawValue, forKey: AppSettingsKey.thumbnailSize)
        await settings.set(thumbnailResolution.rawValue, forKey: AppSettingsKey.thumbnailResolution)
        await settings.set(language.rawValue, forKey: AppSettingsKey.language)
        await settings.set(readerRotation.rawValue, forKey: AppSettingsKey.readerRotation)
        await settings.set(readerDirection.rawValue, forKey: AppSettingsKey.readerDirection)
        await settings.set(readerScaling.rawValue, forKey: AppSettingsKey.readerScaling)
        await settings.set(readerStartPosition.rawValue, forKey: AppSettingsKey.readerStartPosition)
        await settings.set(readerWaitSeconds, forKey: AppSettingsKey.readerWaitSeconds)
        await settings.set(readerKeepScreenOn, forKey: AppSettingsKey.readerKeepScreenOn)
        await settings.set(readerShowClock, forKey: AppSettingsKey.readerShowClock)
        await settings.set(readerShowProgress, forKey: AppSettingsKey.readerShowProgress)
        await settings.set(readerShowBattery, forKey: AppSettingsKey.readerShowBattery)
        await settings.set(readerPageInterval, forKey: AppSettingsKey.readerPageInterval)
        await settings.set(readerUseVolumeKeys, forKey: AppSettingsKey.readerUseVolumeKeys)
        await settings.set(readerReverse, forKey: AppSettingsKey.readerReverse)
        await settings.set(readerFullscreen, forKey: AppSettingsKey.readerFullscreen)
        await settings.set(readerCustomBrightness, forKey: AppSettingsKey.readerCustomBrightness)
        await settings.set(readerBrightness, forKey: AppSettingsKey.readerBrightness)
        await settings.set(downloadDirectory, forKey: AppSettingsKey.downloadDirectory)
        await settings.set(downloadSaveToPhotos, forKey: AppSettingsKey.downloadSaveToPhotos)
        await settings.set(downloadConcurrency, forKey: AppSettingsKey.downloadConcurrency)
        await settings.set(downloadPreloadPages, forKey: AppSettingsKey.downloadPreloadPages)
        await settings.set(downloadListPagination, forKey: AppSettingsKey.downloadListPagination)
        await settings.set(downloadImageSize.rawValue, forKey: AppSettingsKey.downloadImageSize)
        await settings.set(downloadOriginalImage, forKey: AppSettingsKey.downloadOriginalImage)
        await settings.set(downloadTimeout.rawValue, forKey: AppSettingsKey.downloadTimeout)
        await settings.set(downloadOrderAscending, forKey: AppSettingsKey.downloadOrderAscending)
        await settings.set(downloadSyncWhileReading, forKey: AppSettingsKey.downloadSyncWhileReading)
        await settings.set(networkTimeout.rawValue, forKey: AppSettingsKey.networkTimeout)
        await settings.set(networkMaximumConnections, forKey: AppSettingsKey.networkMaximumConnections)
        await settings.set(networkWaitsForConnectivity, forKey: AppSettingsKey.networkWaitsForConnectivity)
        await settings.set(networkProxyMode.rawValue, forKey: AppSettingsKey.networkProxyMode)
        await settings.set(networkProxyHost, forKey: AppSettingsKey.networkProxyHost)
        await settings.set(networkProxyPort, forKey: AppSettingsKey.networkProxyPort)
        await settings.set(networkBuiltInEHentaiHosts, forKey: AppSettingsKey.networkBuiltInEHentaiHosts)
        await settings.set(networkBuiltInExHentaiHosts, forKey: AppSettingsKey.networkBuiltInExHentaiHosts)
        await settings.set(networkCustomHosts, forKey: AppSettingsKey.networkCustomHosts)
        await settings.set(networkUseDoH, forKey: AppSettingsKey.networkUseDoH)
        await settings.set(networkDoHEndpoint, forKey: AppSettingsKey.networkDoHEndpoint)
        await settings.set(networkDoHTimeout, forKey: AppSettingsKey.networkDoHTimeout)
        await settings.set(networkDomainFronting, forKey: AppSettingsKey.networkDomainFronting)
        await settings.set(privacyAppLockEnabled, forKey: AppSettingsKey.privacyAppLockEnabled)
        await settings.set(
            privacyHideAppSwitcherPreview,
            forKey: AppSettingsKey.privacyHideAppSwitcherPreview
        )
        await settings.set(
            privacyScreenCaptureProtection,
            forKey: AppSettingsKey.privacyScreenCaptureProtection
        )
        await settings.set(analyticsConsent.rawValue, forKey: AppSettingsKey.analyticsConsent)
        await settings.set(
            diagnosticsSaveParseErrorResponses,
            forKey: AppSettingsKey.diagnosticsSaveParseErrorResponses
        )
    }

    private func save(_ value: String, key: String) {
        let settings = self.settings
        Task { await settings.set(value, forKey: key) }
    }

    private func save(_ value: Bool, key: String) {
        let settings = self.settings
        Task { await settings.set(value, forKey: key) }
    }

    private func save(_ value: Int, key: String) {
        let settings = self.settings
        Task { await settings.set(value, forKey: key) }
    }

    private func save(_ value: Double, key: String) {
        let settings = self.settings
        Task { await settings.set(value, forKey: key) }
    }
}
