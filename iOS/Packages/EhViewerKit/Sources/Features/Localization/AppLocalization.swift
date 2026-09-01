import Foundation
import SwiftUI

/// Stable keys shared by the SwiftUI shell and the migrated Android resources.
///
/// Keeping the keys independent from the source language means a language change can
/// re-render the current view without rebuilding the navigation model.
public enum AppLocalizationKey: String, CaseIterable, Sendable {
    case navSearch = "nav.search"
    case navHome = "nav.home"
    case navSubscriptions = "nav.subscriptions"
    case navPopular = "nav.popular"
    case navTopLists = "nav.top-lists"
    case navFavorites = "nav.favorites"
    case navBookmarks = "nav.bookmarks"
    case navHistory = "nav.history"
    case navBlacklist = "nav.blacklist"
    case navFilterRules = "nav.filter-rules"
    case navDownloads = "nav.downloads"
    case navSettings = "nav.settings"
    case navBrowse = "nav.browse"
    case navLibrary = "nav.library"
    case navClipboard = "nav.clipboard"
    case navSelectPage = "nav.select-page"
    case navSelectPageDescription = "nav.select-page-description"

    case settingsTitle = "settings.title"
    case settingsHomeAppearance = "settings.home-appearance"
    case settingsLanguage = "settings.language"
    case settingsReader = "settings.reader"
    case settingsDownloads = "settings.downloads"
    case settingsPrivacy = "settings.privacy"
    case settingsNetwork = "settings.network"
    case settingsWiFiMigration = "settings.wifi-migration"
    case settingsDiagnostics = "settings.diagnostics"
    case settingsAbout = "settings.about"
    case settingsAppearance = "settings.appearance"
    case settingsTheme = "settings.theme"
    case settingsTitleAndList = "settings.title-and-list"
    case settingsThumbnails = "settings.thumbnails"
    case settingsSystemAppearance = "settings.system-appearance"
    case settingsInterfaceLanguage = "settings.interface-language"
    case settingsLanguageSelected = "settings.language-selected"

    case themeSystem = "theme.system"
    case themeLight = "theme.light"
    case themeDark = "theme.dark"
    case themeBlack = "theme.black"
    case displayList = "display.list"
    case displayGrid = "display.grid"

    case categoryMisc = "category.misc"
    case categoryDoujinshi = "category.doujinshi"
    case categoryManga = "category.manga"
    case categoryArtistCG = "category.artist-cg"
    case categoryGameCG = "category.game-cg"
    case categoryImageSet = "category.image-set"
    case categoryCosplay = "category.cosplay"
    case categoryAsianPorn = "category.asian-porn"
    case categoryNonH = "category.non-h"
    case categoryWestern = "category.western"
    case categoryUnknown = "category.unknown"
    case categorySelected = "category.selected"
    case categorySelectedWithMask = "category.selected-with-mask"
    case categoryFilter = "category.filter"
    case categoryChoose = "category.choose"

    case actionCancel = "action.cancel"
    case actionSelect = "action.select"
    case actionApply = "action.apply"
    case actionAll = "action.all"
    case actionClearAll = "action.clear-all"
    case actionOK = "action.ok"
    case actionMore = "action.more"
    case actionRetry = "action.retry"
    case actionLoading = "action.loading"
    case actionLoadingMore = "action.loading-more"
    case actionConfirmSearch = "action.confirm-search"

    case galleryUntitled = "gallery.untitled"
    case galleryOpenDetail = "gallery.open-detail"
    case galleryPages = "gallery.pages"
    case galleryRating = "gallery.rating"
    case galleryReadProgress = "gallery.read-progress"
    case galleryNoResults = "gallery.no-results"
    case galleryRefreshHint = "gallery.refresh-hint"

    case tagsSelected = "tags.selected"
    case tagsTitle = "tags.title"
    case tagsGroupLanguage = "tags.group-language"
    case tagsGroupFemale = "tags.group-female"
    case tagsGroupMale = "tags.group-male"
    case tagsGroupCategory = "tags.group-category"
    case tagsGroupOther = "tags.group-other"
    case tagsShowTranslations = "tags.show-translations"
    case tagsUncategorized = "tags.uncategorized"
    case tagsExpandAll = "tags.expand-all"
    case tagsCollapseAll = "tags.collapse-all"
    case tagsClearSelection = "tags.clear-selection"
    case tagsNamespace = "tags.namespace"
    case tagsSelectedValue = "tags.selected-value"
    case tagsNotSelectedValue = "tags.not-selected-value"

    case accessibilityImage = "accessibility.image"
    case accessibilityCategory = "accessibility.category"
    case accessibilityGalleryMetadata = "accessibility.gallery-metadata"
    case accessibilityGalleryProgress = "accessibility.gallery-progress"
    case accessibilityRemoveTag = "accessibility.remove-tag"

    case diagnosticsTitle = "diagnostics.title"
    case diagnosticsLogs = "diagnostics.logs"
    case diagnosticsParseErrors = "diagnostics.parse-errors"
    case diagnosticsSaveParseErrors = "diagnostics.save-parse-errors"
    case diagnosticsSaveParseErrorsDescription = "diagnostics.save-parse-errors-description"
    case diagnosticsLogCount = "diagnostics.log-count"
    case diagnosticsParseFailureCount = "diagnostics.parse-failure-count"
    case diagnosticsExport = "diagnostics.export"
    case diagnosticsExportAgain = "diagnostics.export-again"
    case diagnosticsClear = "diagnostics.clear"
    case diagnosticsClearConfirm = "diagnostics.clear-confirm"
    case diagnosticsCache = "diagnostics.cache"
    case diagnosticsCacheUsage = "diagnostics.cache-usage"
    case diagnosticsClearCache = "diagnostics.clear-cache"
    case diagnosticsNoData = "diagnostics.no-data"
    case diagnosticsExported = "diagnostics.exported"
    case diagnosticsCleared = "diagnostics.cleared"
    case diagnosticsCacheCleared = "diagnostics.cache-cleared"

    case aboutDeclaration = "about.declaration"
    case aboutAuthor = "about.author"
    case aboutProject = "about.project"
    case aboutReleases = "about.releases"
    case aboutIssues = "about.issues"
    case aboutVersion = "about.version"
    case aboutDistribution = "about.distribution"
    case aboutLicenses = "about.licenses"
    case aboutCheckUpdates = "about.check-updates"
    case aboutUpToDate = "about.up-to-date"
    case aboutUpdateAvailable = "about.update-available"
    case aboutManagedByTestFlight = "about.managed-by-testflight"
    case aboutUpdateFailed = "about.update-failed"
    case licensesTitle = "licenses.title"
    case licensesApplication = "licenses.application"
    case licensesDependencies = "licenses.dependencies"
    case licensesOfflineDescription = "licenses.offline-description"
}

public enum AppLocalization {
    public static func string(
        _ key: AppLocalizationKey,
        locale: Locale = .current
    ) -> String {
        localizedBundle(for: locale).localizedString(
            forKey: key.rawValue,
            value: key.rawValue,
            table: "Localizable"
        )
    }

    public static func format(
        _ key: AppLocalizationKey,
        locale: Locale,
        _ arguments: CVarArg...
    ) -> String {
        String(format: string(key, locale: locale), locale: locale, arguments: arguments)
    }

    private static func localizedBundle(for locale: Locale) -> Bundle {
        let identifiers: [String] = [
            locale.identifier,
            locale.identifier.replacingOccurrences(of: "-", with: "_"),
            locale.identifier.lowercased(),
            locale.language.languageCode?.identifier,
            "en"
        ].compactMap { $0 }

        for identifier in identifiers {
            if let path = Bundle.module.path(forResource: identifier, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle
            }
        }
        return .module
    }
}

/// A locale-aware text view that explicitly resolves strings from the Features resource bundle.
/// This is used instead of relying on the main app bundle so package previews and tests use the
/// same translations as the installed app.
public struct AppText: View {
    @Environment(\.locale) private var locale

    private let key: AppLocalizationKey

    public init(_ key: AppLocalizationKey) {
        self.key = key
    }

    public var body: some View {
        Text(AppLocalization.string(key, locale: locale))
    }
}
