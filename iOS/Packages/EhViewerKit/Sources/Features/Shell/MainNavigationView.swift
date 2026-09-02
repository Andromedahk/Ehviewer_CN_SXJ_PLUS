import Domain
import DownloadCore
import EHNetworking
import Foundation
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

public enum MainNavigationItem: String, CaseIterable, Hashable, Sendable {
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

    public var title: String {
        switch self {
        case .search: "搜索"
        case .home: "首页"
        case .subscriptions: "订阅"
        case .popular: "热门"
        case .topLists: "排行榜"
        case .favorites: "本地收藏"
        case .bookmarks: "书签"
        case .history: "历史"
        case .blacklist: "黑名单"
        case .filterRules: "过滤规则"
        case .downloads: "下载"
        case .settings: "设置"
        }
    }

    public var localizationKey: AppLocalizationKey {
        switch self {
        case .search: .navSearch
        case .home: .navHome
        case .subscriptions: .navSubscriptions
        case .popular: .navPopular
        case .topLists: .navTopLists
        case .favorites: .navFavorites
        case .bookmarks: .navBookmarks
        case .history: .navHistory
        case .blacklist: .navBlacklist
        case .filterRules: .navFilterRules
        case .downloads: .navDownloads
        case .settings: .navSettings
        }
    }

    public func localizedTitle(locale: Locale = .current) -> String {
        AppLocalization.string(localizationKey, locale: locale)
    }

    public var systemImage: String {
        switch self {
        case .search: AppIcon.search.systemName
        case .home: AppIcon.home.systemName
        case .subscriptions: AppIcon.subscriptions.systemName
        case .popular: AppIcon.popular.systemName
        case .topLists: AppIcon.topLists.systemName
        case .favorites: AppIcon.favorites.systemName
        case .bookmarks: AppIcon.bookmarks.systemName
        case .history: AppIcon.history.systemName
        case .blacklist: AppIcon.blacklist.systemName
        case .filterRules: AppIcon.filterRules.systemName
        case .downloads: AppIcon.downloads.systemName
        case .settings: AppIcon.settings.systemName
        }
    }
}

/// The top-level navigation shell. NavigationSplitView collapses to a compact stack on iPhone.
public struct MainNavigationView: View {
    @Environment(\.locale) private var locale

    @Binding private var selection: MainNavigationItem?
    @Binding private var pendingExternalRoute: ExternalEntryRoute?
    @ObservedObject private var themeStore: ThemeStore
    @ObservedObject private var appSettings: AppSettingsStore
    @StateObject private var searchSessionStore: SearchSessionStore

    private let authentication: AuthenticationSnapshot
    private let isGuestMode: Bool
    private let galleryRepository: any GalleryListRepository
    private let galleryDetailRepository: any GalleryDetailRepository
    private let galleryServerRepository: any GalleryServerInteractionRepository
    private let libraryRepository: any LibraryRepository
    private let downloadRepository: any DownloadRepository
    private let downloadController: any GalleryDownloadControlling
    private let downloadMaintenance: any DownloadMaintenanceControlling
    private let localTagRepository: any LocalGalleryTagRepository
    private let localTagMaintenance: any LocalTagMaintenanceControlling
    private let remoteFileDownloader: any RemoteFileDownloading
    private let readerPipeline: ReaderPipeline
    private let localGalleryLibrary: any LocalGalleryLibrary
    private let networking: EhAPIClient
    private let smbStorage: (any SMBStorageManaging)?
    private let storageMigration: (any StorageMigrationControlling)?
    private let nasIntegrity: (any NASIntegrityControlling)?
    private let nasDeletionQueue: (any NASDeletionQueueing)?
    private let galleryArchive: (any LocalGalleryArchiveControlling)?
    private let lanMigration: (any LANMigrationControlling)?
    private let authenticator: (any BiometricAuthenticating)?
    private let diagnostics: any DiagnosticLogManaging
    private let cacheMaintenance: any CacheMaintenanceManaging
    private let appInfo: AppVersionInfo
    private let versionChecker: any VersionChecking
    private let settings: any SettingsStore
    private let searchRepository: any SearchRulesRepository
    private let onSignOut: () -> Void
    private let onRequestSignIn: () -> Void

    @State private var detailPath = NavigationPath()
    @State private var pendingArchiveURL: URL?
    @State private var externalErrorMessage: String?

    public init(
        selection: Binding<MainNavigationItem?>,
        authentication: AuthenticationSnapshot,
        isGuestMode: Bool = false,
        galleryRepository: any GalleryListRepository,
        galleryDetailRepository: any GalleryDetailRepository,
        galleryServerRepository: any GalleryServerInteractionRepository,
        libraryRepository: any LibraryRepository,
        downloadRepository: any DownloadRepository,
        downloadController: any GalleryDownloadControlling,
        downloadMaintenance: any DownloadMaintenanceControlling,
        localTagRepository: any LocalGalleryTagRepository,
        localTagMaintenance: any LocalTagMaintenanceControlling,
        remoteFileDownloader: any RemoteFileDownloading,
        readerPipeline: ReaderPipeline,
        localGalleryLibrary: any LocalGalleryLibrary,
        settings: any SettingsStore,
        searchRepository: any SearchRulesRepository,
        themeStore: ThemeStore,
        appSettings: AppSettingsStore,
        smbStorage: (any SMBStorageManaging)? = nil,
        storageMigration: (any StorageMigrationControlling)? = nil,
        nasIntegrity: (any NASIntegrityControlling)? = nil,
        nasDeletionQueue: (any NASDeletionQueueing)? = nil,
        galleryArchive: (any LocalGalleryArchiveControlling)? = nil,
        lanMigration: (any LANMigrationControlling)? = nil,
        authenticator: (any BiometricAuthenticating)? = nil,
        networking: EhAPIClient,
        diagnostics: any DiagnosticLogManaging,
        cacheMaintenance: any CacheMaintenanceManaging,
        appInfo: AppVersionInfo,
        versionChecker: any VersionChecking,
        pendingExternalRoute: Binding<ExternalEntryRoute?> = .constant(nil),
        onSignOut: @escaping () -> Void = {},
        onRequestSignIn: @escaping () -> Void = {},
        onOpenClipboard: @escaping () -> Void = {}
    ) {
        _selection = selection
        _pendingExternalRoute = pendingExternalRoute
        _themeStore = ObservedObject(wrappedValue: themeStore)
        _appSettings = ObservedObject(wrappedValue: appSettings)
        _searchSessionStore = StateObject(wrappedValue: SearchSessionStore(settings: settings))
        self.authentication = authentication
        self.isGuestMode = isGuestMode
        self.galleryRepository = galleryRepository
        self.galleryDetailRepository = galleryDetailRepository
        self.galleryServerRepository = galleryServerRepository
        self.libraryRepository = libraryRepository
        self.downloadRepository = downloadRepository
        self.downloadController = downloadController
        self.downloadMaintenance = downloadMaintenance
        self.localTagRepository = localTagRepository
        self.localTagMaintenance = localTagMaintenance
        self.remoteFileDownloader = remoteFileDownloader
        self.readerPipeline = readerPipeline
        self.localGalleryLibrary = localGalleryLibrary
        self.networking = networking
        self.smbStorage = smbStorage
        self.storageMigration = storageMigration
        self.nasIntegrity = nasIntegrity
        self.nasDeletionQueue = nasDeletionQueue
        self.galleryArchive = galleryArchive
        self.lanMigration = lanMigration
        self.authenticator = authenticator
        self.diagnostics = diagnostics
        self.cacheMaintenance = cacheMaintenance
        self.appInfo = appInfo
        self.versionChecker = versionChecker
        self.settings = settings
        self.searchRepository = searchRepository
        self.onSignOut = onSignOut
        self.onRequestSignIn = onRequestSignIn
        self.onOpenClipboard = onOpenClipboard
    }

    private let onOpenClipboard: () -> Void

    public var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            NavigationStack(path: $detailPath) {
                Group {
                    if let selection {
                        destination(for: selection)
                    } else {
                        ContentUnavailableView {
                            Label {
                                AppText(.navSelectPage)
                            } icon: {
                                Image(systemName: "sidebar.left")
                            }
                        } description: {
                            AppText(.navSelectPageDescription)
                        }
                    }
                }
                .navigationDestination(for: GalleryNavigationTarget.self) { target in
                    destination(for: target)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(themeStore.selection == .black ? .white : .accentColor)
        .onChange(of: selection) {
            detailPath = NavigationPath()
        }
        .onChange(of: pendingExternalRoute, initial: true) { _, route in
            guard let route else { return }
            pendingExternalRoute = nil
            openExternalRoute(route)
        }
        .alert("无法打开内容", isPresented: externalErrorBinding) {
            Button("好", role: .cancel) { externalErrorMessage = nil }
        } message: {
            Text(externalErrorMessage ?? "请检查链接或文件后重试。")
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Section {
                navigationRow(.search)
                navigationRow(.home)
                navigationRow(.subscriptions)
                navigationRow(.popular)
                navigationRow(.topLists)
            } header: {
                AppText(.navBrowse)
            }

            Section {
                navigationRow(.favorites)
                navigationRow(.bookmarks)
                navigationRow(.history)
                navigationRow(.blacklist)
                navigationRow(.filterRules)
                navigationRow(.downloads)
            } header: {
                AppText(.navLibrary)
            }

            Section {
                navigationRow(.settings)
            }
        }
        .navigationTitle("EhViewer")
        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        .toolbar {
            ToolbarItem {
                Button {
                    onOpenClipboard()
                } label: {
                    Label {
                        AppText(.navClipboard)
                    } icon: {
                        Image(systemName: AppIcon.clipboard.systemName)
                    }
                }
                .accessibilityLabel(AppLocalization.string(.navClipboard, locale: locale))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AccountHeaderView(
                authentication: authentication,
                isGuestMode: isGuestMode,
                onSignOut: onSignOut,
                onRequestSignIn: onRequestSignIn
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    private func navigationRow(_ item: MainNavigationItem) -> some View {
        Label {
            AppText(item.localizationKey)
        } icon: {
            Image(systemName: item.systemImage)
        }
            .tag(item)
    }

    @ViewBuilder
    private func destination(for item: MainNavigationItem) -> some View {
        switch item {
        case .search:
            GallerySearchView(
                settings: settings,
                searchRepository: searchRepository,
                sessionStore: searchSessionStore,
                onSearch: { query in
                    searchSessionStore.begin(.text(query))
                    navigate(.search(query))
                },
                onImageSearch: { request in
                    searchSessionStore.begin(.image)
                    navigate(.imageSearch(request))
                },
                onResume: {
                    navigate(.resumeSearch)
                }
            )
        case .home:
            galleryPage(source: .home)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    homeSearchButton
                }
        case .subscriptions:
            if authentication.isSignedIn {
                galleryPage(source: .subscriptions)
            } else {
                loginRequiredPage(title: item.localizedTitle(locale: locale))
            }
        case .popular:
            galleryPage(source: .popular)
        case .topLists:
            TopListsView(repository: galleryRepository, onNavigate: navigate)
        case .favorites:
            FavoritesView(repository: libraryRepository, onSelect: openGallery)
        case .bookmarks:
            BookmarksView(repository: libraryRepository, onSelect: openGallery)
        case .history:
            HistoryView(repository: libraryRepository, onSelect: openGallery)
        case .blacklist:
            CommentBlacklistView(repository: searchRepository)
        case .filterRules:
            FilterRulesView(repository: searchRepository)
        case .downloads:
            DownloadsView(
                repository: downloadRepository,
                controller: downloadController,
                maintenance: downloadMaintenance,
                localTagRepository: localTagRepository,
                localTagMaintenance: localTagMaintenance,
                localGalleryLibrary: localGalleryLibrary,
                readerConfiguration: appSettings.readerConfiguration,
                onOpenGallery: openGallery,
                onRead: { gallery in
                    navigate(.reader(gallery: gallery, initialPage: nil))
                },
                pendingArchiveURL: $pendingArchiveURL
            )
        case .settings:
            SettingsRootView(
                themeStore: themeStore,
                settings: appSettings,
                smbStorage: smbStorage,
                storageMigration: storageMigration,
                nasIntegrity: nasIntegrity,
                nasDeletionQueue: nasDeletionQueue,
                galleryArchive: galleryArchive,
                lanMigration: lanMigration,
                authenticator: authenticator,
                diagnostics: diagnostics,
                cacheMaintenance: cacheMaintenance,
                appInfo: appInfo,
                versionChecker: versionChecker,
                onApplyNetworkSettings: applyNetworkSettings
            )
        }
    }

    private func applyNetworkSettings() async -> Bool {
        guard let effective = try? appSettings.makeNetworkConfiguration() else {
            return false
        }
        await networking.apply(
            configuration: effective.request,
            advancedConfiguration: effective.advanced
        )
        return true
    }

    private func galleryPage(source: GalleryListSource) -> some View {
        GalleryBrowserView(
            query: GalleryListQuery(source: source),
            repository: galleryRepository,
            onSelect: { gallery in
                guard let token = gallery.token, !token.isEmpty else { return }
                navigate(.gallery(gid: gallery.gid, token: token))
            }
        )
    }

    private var homeSearchButton: some View {
        Button {
            selection = .search
        } label: {
            Label("搜索图库", systemImage: "magnifyingglass")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityHint("打开普通、高级和标签搜索")
    }

    @ViewBuilder
    private func destination(for target: GalleryNavigationTarget) -> some View {
        switch target {
        case let .gallery(gid, token):
            GalleryDetailView(
                gid: gid,
                token: token,
                repository: galleryDetailRepository,
                serverRepository: galleryServerRepository,
                libraryRepository: libraryRepository,
                downloadRepository: downloadRepository,
                downloadController: downloadController,
                remoteFileDownloader: remoteFileDownloader,
                onNavigate: navigate
            )
        case let .reader(gallery, initialPage):
            ReaderView(
                gallery: gallery,
                pipeline: readerPipeline,
                libraryRepository: libraryRepository,
                configuration: appSettings.readerConfiguration,
                initialPage: initialPage
            )
        case let .list(query):
            GalleryBrowserView(
                query: query,
                repository: galleryRepository,
                onSelect: { gallery in
                    guard let token = gallery.token, !token.isEmpty else { return }
                    navigate(.gallery(gid: gallery.gid, token: token))
                }
            )
        case let .search(searchQuery):
            searchResultPage(
                query: searchQuery.listQuery,
                origin: .text(searchQuery)
            )
        case let .imageSearch(request):
            searchResultPage(
                query: GalleryListQuery(source: .imageSearch),
                origin: .image,
                imageSearchRequest: request
            )
        case .resumeSearch:
            if let session = searchSessionStore.state,
               let snapshot = session.snapshot {
                searchResultPage(
                    query: snapshot.query,
                    origin: session.origin,
                    restoredSnapshot: snapshot
                )
            } else {
                ContentUnavailableView(
                    "没有可恢复的搜索",
                    systemImage: "magnifyingglass"
                )
            }
        }
    }

    private func searchResultPage(
        query: GalleryListQuery,
        origin: SearchSessionOrigin,
        restoredSnapshot: GalleryListSnapshot? = nil,
        imageSearchRequest: GalleryImageSearchRequest? = nil
    ) -> some View {
        GalleryBrowserView(
            query: query,
            repository: galleryRepository,
            restoredSnapshot: restoredSnapshot,
            imageSearchRequest: imageSearchRequest,
            onSnapshot: { snapshot in
                searchSessionStore.update(snapshot: snapshot, for: origin)
            },
            onSelect: { gallery in
                guard let token = gallery.token, !token.isEmpty else { return }
                navigate(.gallery(gid: gallery.gid, token: token))
            }
        )
    }

    private func navigate(_ target: GalleryNavigationTarget) {
        detailPath.append(target)
    }

    private var externalErrorBinding: Binding<Bool> {
        Binding(
            get: { externalErrorMessage != nil },
            set: { if !$0 { externalErrorMessage = nil } }
        )
    }

    private func openExternalRoute(_ route: ExternalEntryRoute) {
        switch route {
        case let .gallery(gid, token, _):
            selection = .home
            navigate(.gallery(gid: gid, token: token))
        case let .list(query):
            selection = .home
            navigate(.list(query))
        case let .search(query):
            selection = .search
            searchSessionStore.begin(.text(query))
            navigate(.search(query))
        case let .imageFile(url):
            selection = .search
            Task { @MainActor in
                do {
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    guard !data.isEmpty else {
                        externalErrorMessage = "分享的图片为空。"
                        return
                    }
                    let request = GalleryImageSearchRequest(
                        imageData: data,
                        fileName: url.lastPathComponent.isEmpty ? "shared-image.jpg" : url.lastPathComponent,
                        mimeType: Self.mimeType(for: url),
                        useSimilarityScan: true,
                        onlySearchCovers: false,
                        showExpunged: true
                    )
                    searchSessionStore.begin(.image)
                    navigate(.imageSearch(request))
                    Self.removeTemporarySharedFile(url)
                } catch {
                    externalErrorMessage = "无法读取分享的图片。"
                }
            }
        case let .archiveFile(url):
            selection = .downloads
            pendingArchiveURL = url
        case let .invalid(message):
            externalErrorMessage = message
        }
    }

    private static func mimeType(for url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/jpeg"
    }

    private static func removeTemporarySharedFile(_ url: URL) {
        guard url.pathComponents.contains("Incoming") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func openGallery(_ gallery: Gallery) {
        guard let token = gallery.token, !token.isEmpty else { return }
        navigate(.gallery(gid: gallery.gid, token: token))
    }

    private func loginRequiredPage(title: String) -> some View {
        ContentUnavailableView {
            Label("登录后使用\(title)", systemImage: "person.crop.circle.badge.lock")
        } description: {
            Text("游客模式可以浏览公开内容，但这个入口需要账号。")
        } actions: {
            Button("去登录", action: onRequestSignIn)
                .buttonStyle(.borderedProminent)
        }
        .navigationTitle(title)
    }
}

public struct AccountHeaderView: View {
    private let authentication: AuthenticationSnapshot
    private let isGuestMode: Bool
    private let onSignOut: () -> Void
    private let onRequestSignIn: () -> Void

    public init(
        authentication: AuthenticationSnapshot,
        isGuestMode: Bool,
        onSignOut: @escaping () -> Void = {},
        onRequestSignIn: @escaping () -> Void = {}
    ) {
        self.authentication = authentication
        self.isGuestMode = isGuestMode
        self.onSignOut = onSignOut
        self.onRequestSignIn = onRequestSignIn
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: authentication.isSignedIn ? "person.crop.circle.fill" : "person.crop.circle")
                .font(.title2)
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(authentication.isSignedIn ? "已登录" : (isGuestMode ? "游客模式" : "未登录"))
                    .font(.subheadline.weight(.semibold))
                Text(authentication.isSignedIn ? siteTitle : "公开内容浏览")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            if authentication.isSignedIn {
                Button(action: onSignOut) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("退出登录")
            } else if isGuestMode {
                Button("登录", action: onRequestSignIn)
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
    }

    private var siteTitle: String {
        authentication.selectedSite == .exHentai ? "ExHentai" : "E-Hentai"
    }
}
