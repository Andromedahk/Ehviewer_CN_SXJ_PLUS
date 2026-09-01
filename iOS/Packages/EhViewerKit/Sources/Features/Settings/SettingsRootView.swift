import Foundation
import Domain
import SwiftUI

/// The shell-level settings hierarchy. Each child owns only its form state; persistence remains
/// in the shared AppSettingsStore so other features can observe the same choices.
public struct SettingsRootView: View {
    @ObservedObject private var themeStore: ThemeStore
    @ObservedObject private var settings: AppSettingsStore
    private let smbStorage: (any SMBStorageManaging)?
    private let storageMigration: (any StorageMigrationControlling)?
    private let nasIntegrity: (any NASIntegrityControlling)?
    private let nasDeletionQueue: (any NASDeletionQueueing)?
    private let galleryArchive: (any LocalGalleryArchiveControlling)?
    private let lanMigration: (any LANMigrationControlling)?
    private let authenticator: (any BiometricAuthenticating)?
    private let onApplyNetworkSettings: (() async -> Bool)?

    public init(
        themeStore: ThemeStore,
        settings: AppSettingsStore,
        smbStorage: (any SMBStorageManaging)? = nil,
        storageMigration: (any StorageMigrationControlling)? = nil,
        nasIntegrity: (any NASIntegrityControlling)? = nil,
        nasDeletionQueue: (any NASDeletionQueueing)? = nil,
        galleryArchive: (any LocalGalleryArchiveControlling)? = nil,
        lanMigration: (any LANMigrationControlling)? = nil,
        authenticator: (any BiometricAuthenticating)? = nil,
        onApplyNetworkSettings: (() async -> Bool)? = nil
    ) {
        _themeStore = ObservedObject(wrappedValue: themeStore)
        _settings = ObservedObject(wrappedValue: settings)
        self.smbStorage = smbStorage
        self.storageMigration = storageMigration
        self.nasIntegrity = nasIntegrity
        self.nasDeletionQueue = nasDeletionQueue
        self.galleryArchive = galleryArchive
        self.lanMigration = lanMigration
        self.authenticator = authenticator
        self.onApplyNetworkSettings = onApplyNetworkSettings
    }

    public var body: some View {
        Form {
            Section {
                NavigationLink {
                    AppearanceSettingsView(themeStore: themeStore, settings: settings)
                } label: {
                    Label("首页与外观", systemImage: "paintbrush")
                }

                NavigationLink {
                    LanguageSettingsView(settings: settings)
                } label: {
                    Label("语言", systemImage: "character")
                }

                NavigationLink {
                    ReaderSettingsView(settings: settings)
                } label: {
                    Label("阅读", systemImage: "book.pages")
                }

                NavigationLink {
                    DownloadSettingsView(
                        settings: settings,
                        smbStorage: smbStorage,
                        storageMigration: storageMigration,
                        nasIntegrity: nasIntegrity,
                        nasDeletionQueue: nasDeletionQueue,
                        galleryArchive: galleryArchive
                    )
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                }
            }

            Section {
                NavigationLink {
                    PrivacySettingsView(settings: settings, authenticator: authenticator)
                } label: {
                    Label("隐私", systemImage: "hand.raised")
                }

                NavigationLink {
                    NetworkSettingsView(
                        settings: settings,
                        onApply: onApplyNetworkSettings
                    )
                } label: {
                    Label("网络与高级", systemImage: "network")
                }

                if let lanMigration {
                    NavigationLink {
                        LANMigrationView(controller: lanMigration)
                    } label: {
                        Label("Wi-Fi 数据迁移", systemImage: "iphone.and.arrow.forward")
                    }
                }

                NavigationLink {
                    PlaceholderSettingsView(
                        title: "关于",
                        systemImage: "info.circle",
                        message: "版本、许可和项目链接将在此处统一管理。"
                    )
                } label: {
                    Label("关于", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("设置")
    }
}

public struct AppearanceSettingsView: View {
    @ObservedObject private var themeStore: ThemeStore
    @ObservedObject private var settings: AppSettingsStore

    public init(themeStore: ThemeStore, settings: AppSettingsStore) {
        _themeStore = ObservedObject(wrappedValue: themeStore)
        _settings = ObservedObject(wrappedValue: settings)
    }

    public var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: themeBinding) {
                    ForEach(AppTheme.allCases, id: \.self) { theme in
                        Label(theme.title, systemImage: icon(for: theme))
                            .tag(theme)
                    }
                }
                .pickerStyle(.inline)

                if themeStore.selection == .black {
                    Label("纯黑主题会使用深色系统外观并将主要背景设为纯黑。", systemImage: "moon.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("标题与列表") {
                Toggle("显示标题", isOn: binding(get: \.showTitles, set: settings.setShowTitles))
                Toggle(
                    "同时显示日文标题",
                    isOn: binding(get: \.showJapaneseTitles, set: settings.setShowJapaneseTitles)
                )
                Picker(
                    "首页显示方式",
                    selection: binding(get: \.displayMode, set: settings.setDisplayMode)
                ) {
                    ForEach(GalleryDisplayMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.systemImage)
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Toggle(
                    "显示阅读进度",
                    isOn: binding(get: \.showReadProgress, set: settings.setShowReadProgress)
                )
                Toggle(
                    "显示图库页数",
                    isOn: binding(get: \.showGalleryPages, set: settings.setShowGalleryPages)
                )
            }

            Section("缩略图") {
                Toggle(
                    "显示缩略图",
                    isOn: binding(get: \.showThumbnails, set: settings.setShowThumbnails)
                )
                Picker(
                    "缩略图大小",
                    selection: binding(get: \.thumbnailSize, set: settings.setThumbnailSize)
                ) {
                    ForEach(ThumbnailSizeSetting.allCases, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
                Picker(
                    "缩略图清晰度",
                    selection: binding(
                        get: \.thumbnailResolution,
                        set: settings.setThumbnailResolution
                    )
                ) {
                    ForEach(ThumbnailResolutionSetting.allCases, id: \.self) { resolution in
                        Text(resolution.title).tag(resolution)
                    }
                }
            }

            Section("系统外观") {
                HStack {
                    Label("当前系统主题", systemImage: "circle.lefthalf.filled")
                    Spacer()
                    Text("由系统决定")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("首页与外观")
    }

    private var themeBinding: Binding<AppTheme> {
        Binding(
            get: { themeStore.selection },
            set: { themeStore.setSelection($0) }
        )
    }

    private func binding<Value>(
        get: KeyPath<AppSettingsStore, Value>,
        set: @escaping @MainActor (Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: get] },
            set: { value in
                Task { @MainActor in set(value) }
            }
        )
    }

    private func icon(for theme: AppTheme) -> String {
        switch theme {
        case .automatic: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        case .black: "moon.fill"
        }
    }
}

public struct LanguageSettingsView: View {
    @ObservedObject private var settings: AppSettingsStore

    public init(settings: AppSettingsStore) {
        _settings = ObservedObject(wrappedValue: settings)
    }

    public var body: some View {
        Form {
            Section("应用语言") {
                Picker(
                    "界面语言",
                    selection: binding(get: \.language, set: settings.setLanguage)
                ) {
                    ForEach(AppLanguageSetting.allCases, id: \.self) { language in
                        Text(language.title).tag(language)
                    }
                }
                .pickerStyle(.inline)
            }

            Section {
                Label(
                    "已选择 \(settings.language.title)。已有页面会逐步使用统一的本地化资源。",
                    systemImage: "globe"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("语言")
    }

    private func binding<Value>(
        get: KeyPath<AppSettingsStore, Value>,
        set: @escaping @MainActor (Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: get] },
            set: { value in
                Task { @MainActor in set(value) }
            }
        )
    }
}

public struct ReaderSettingsView: View {
    @ObservedObject private var settings: AppSettingsStore

    public init(settings: AppSettingsStore) {
        _settings = ObservedObject(wrappedValue: settings)
    }

    public var body: some View {
        Form {
            Section("阅读方向") {
                Picker(
                    "屏幕方向",
                    selection: binding(get: \.readerRotation, set: settings.setReaderRotation)
                ) {
                    ForEach(ReaderRotationSetting.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                Picker(
                    "翻页方向",
                    selection: binding(get: \.readerDirection, set: settings.setReaderDirection)
                ) {
                    ForEach(ReaderDirectionSetting.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                Picker(
                    "缩放方式",
                    selection: binding(get: \.readerScaling, set: settings.setReaderScaling)
                ) {
                    ForEach(ReaderScalingSetting.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                Picker(
                    "开页位置",
                    selection: binding(
                        get: \.readerStartPosition,
                        set: settings.setReaderStartPosition
                    )
                ) {
                    ForEach(ReaderStartPositionSetting.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
            }

            Section("翻页") {
                Stepper(
                    value: binding(get: \.readerWaitSeconds, set: settings.setReaderWaitSeconds),
                    in: 0...60
                ) {
                    LabeledContent("自动翻页等待", value: waitTitle)
                }
                Stepper(
                    value: binding(get: \.readerPageInterval, set: settings.setReaderPageInterval),
                    in: 0...5,
                    step: 0.5
                ) {
                    LabeledContent("翻页间隔", value: intervalTitle)
                }
                Toggle(
                    "阅读时保持屏幕常亮",
                    isOn: binding(get: \.readerKeepScreenOn, set: settings.setReaderKeepScreenOn)
                )
                Toggle(
                    "音量键翻页",
                    isOn: binding(get: \.readerUseVolumeKeys, set: settings.setReaderUseVolumeKeys)
                )
                Toggle(
                    "反转阅读顺序",
                    isOn: binding(get: \.readerReverse, set: settings.setReaderReverse)
                )
                Toggle(
                    "全屏阅读",
                    isOn: binding(get: \.readerFullscreen, set: settings.setReaderFullscreen)
                )
            }

            Section("阅读信息") {
                Toggle(
                    "显示时钟",
                    isOn: binding(get: \.readerShowClock, set: settings.setReaderShowClock)
                )
                Toggle(
                    "显示进度",
                    isOn: binding(get: \.readerShowProgress, set: settings.setReaderShowProgress)
                )
                Toggle(
                    "显示电量",
                    isOn: binding(get: \.readerShowBattery, set: settings.setReaderShowBattery)
                )
            }

            Section("亮度") {
                Toggle(
                    "自定义阅读亮度",
                    isOn: binding(
                        get: \.readerCustomBrightness,
                        set: settings.setReaderCustomBrightness
                    )
                )
                HStack {
                    Image(systemName: "sun.min")
                    Slider(
                        value: binding(get: \.readerBrightness, set: settings.setReaderBrightness),
                        in: 0...1
                    )
                    Image(systemName: "sun.max.fill")
                }
                .disabled(!settings.readerCustomBrightness)
                Text(settings.readerCustomBrightness
                     ? "进入阅读器时应用，退出或切到后台时恢复原亮度。"
                     : "关闭时保持系统当前亮度。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("阅读")
    }

    private var waitTitle: String {
        settings.readerWaitSeconds == 0 ? "关闭" : "\(settings.readerWaitSeconds) 秒"
    }

    private var intervalTitle: String {
        settings.readerPageInterval == 0
            ? "关闭"
            : String(format: "%.1f 秒", settings.readerPageInterval)
    }

    private func binding<Value>(
        get: KeyPath<AppSettingsStore, Value>,
        set: @escaping @MainActor (Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: get] },
            set: { value in
                Task { @MainActor in set(value) }
            }
        )
    }
}

public struct DownloadSettingsView: View {
    @ObservedObject private var settings: AppSettingsStore
    private let smbStorage: (any SMBStorageManaging)?
    private let storageMigration: (any StorageMigrationControlling)?
    private let nasIntegrity: (any NASIntegrityControlling)?
    private let nasDeletionQueue: (any NASDeletionQueueing)?
    private let galleryArchive: (any LocalGalleryArchiveControlling)?

    public init(
        settings: AppSettingsStore,
        smbStorage: (any SMBStorageManaging)? = nil,
        storageMigration: (any StorageMigrationControlling)? = nil,
        nasIntegrity: (any NASIntegrityControlling)? = nil,
        nasDeletionQueue: (any NASDeletionQueueing)? = nil,
        galleryArchive: (any LocalGalleryArchiveControlling)? = nil
    ) {
        _settings = ObservedObject(wrappedValue: settings)
        self.smbStorage = smbStorage
        self.storageMigration = storageMigration
        self.nasIntegrity = nasIntegrity
        self.nasDeletionQueue = nasDeletionQueue
        self.galleryArchive = galleryArchive
    }

    public var body: some View {
        Form {
            Section("下载位置") {
                TextField(
                    "目录名称",
                    text: binding(get: \.downloadDirectory, set: settings.setDownloadDirectory)
                )
                Label(
                    "文件会保存到 App 沙盒的该目录；需要在系统 Files 中使用时，再从下载页导出。",
                    systemImage: "folder"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Toggle(
                    "完成后保存到照片",
                    isOn: binding(get: \.downloadSaveToPhotos, set: settings.setDownloadSaveToPhotos)
                )
                if let smbStorage {
                    NavigationLink {
                        SMBStorageSettingsView(
                            storage: smbStorage,
                            migration: storageMigration,
                            integrity: nasIntegrity,
                            deletionQueue: nasDeletionQueue
                        )
                    } label: {
                        Label("原图存储", systemImage: "externaldrive.connected.to.line.below")
                    }
                }
            }

            Section("任务") {
                Picker(
                    "并发任务数",
                    selection: binding(
                        get: \.downloadConcurrency,
                        set: settings.setDownloadConcurrency
                    )
                ) {
                    ForEach([1, 3, 5, 7], id: \.self) { value in
                        Text("\(value)").tag(value)
                    }
                }
                Stepper(
                    value: binding(
                        get: \.downloadPreloadPages,
                        set: settings.setDownloadPreloadPages
                    ),
                    in: 0...10
                ) {
                    LabeledContent("阅读预加载页数", value: "\(settings.downloadPreloadPages)")
                }
                Toggle(
                    "下载列表分页",
                    isOn: binding(
                        get: \.downloadListPagination,
                        set: settings.setDownloadListPagination
                    )
                )
                Toggle(
                    "阅读时保存已读页面",
                    isOn: binding(
                        get: \.downloadSyncWhileReading,
                        set: settings.setDownloadSyncWhileReading
                    )
                )
            }

            Section("图片") {
                Picker(
                    "图片尺寸",
                    selection: binding(get: \.downloadImageSize, set: settings.setDownloadImageSize)
                ) {
                    ForEach(DownloadImageSizeSetting.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                Toggle(
                    "优先下载原图",
                    isOn: binding(
                        get: \.downloadOriginalImage,
                        set: settings.setDownloadOriginalImage
                    )
                )
                Toggle(
                    "按页码升序下载",
                    isOn: binding(
                        get: \.downloadOrderAscending,
                        set: settings.setDownloadOrderAscending
                    )
                )
            }

            Section("网络") {
                Picker(
                    "下载超时",
                    selection: binding(get: \.downloadTimeout, set: settings.setDownloadTimeout)
                ) {
                    ForEach(DownloadTimeoutSetting.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                Text("队列、重试和后台传输由 DownloadCore 统一管理。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let galleryArchive {
                Section("归档与维护") {
                    NavigationLink {
                        GalleryArchiveView(controller: galleryArchive)
                    } label: {
                        Label("逐画廊 ZIP 归档", systemImage: "doc.zipper")
                    }
                    Text("将本地已完成下载分别归档到 Files 可见目录，并支持暂停、恢复和空间检查。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("下载")
    }

    private func binding<Value>(
        get: KeyPath<AppSettingsStore, Value>,
        set: @escaping @MainActor (Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: get] },
            set: { value in
                Task { @MainActor in set(value) }
            }
        )
    }
}

public struct NetworkSettingsView: View {
    @ObservedObject private var settings: AppSettingsStore
    private let onApply: (() async -> Bool)?
    @State private var validationMessage: String?
    @State private var validationSucceeded = false

    public init(
        settings: AppSettingsStore,
        onApply: (() async -> Bool)? = nil
    ) {
        _settings = ObservedObject(wrappedValue: settings)
        self.onApply = onApply
    }

    public var body: some View {
        Form {
            Section("连接") {
                Picker(
                    "请求超时",
                    selection: binding(get: \.networkTimeout, set: settings.setNetworkTimeout)
                ) {
                    ForEach(NetworkTimeoutSetting.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                Picker(
                    "单主机连接数",
                    selection: binding(
                        get: \.networkMaximumConnections,
                        set: settings.setNetworkMaximumConnections
                    )
                ) {
                    ForEach([2, 4, 6, 8, 12], id: \.self) { value in
                        Text("\(value)").tag(value)
                    }
                }
                Toggle(
                    "网络不可用时等待连接",
                    isOn: binding(
                        get: \.networkWaitsForConnectivity,
                        set: settings.setNetworkWaitsForConnectivity
                    )
                )
            }

            Section("代理") {
                Picker(
                    "代理模式",
                    selection: binding(
                        get: \.networkProxyMode,
                        set: settings.setNetworkProxyMode
                    )
                ) {
                    ForEach(NetworkProxyMode.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                if settings.networkProxyMode == .http || settings.networkProxyMode == .socks5 {
                    TextField(
                        "主机",
                        text: binding(get: \.networkProxyHost, set: settings.setNetworkProxyHost)
                    )
                    .autocorrectionDisabled()
                    TextField(
                        "端口",
                        value: binding(get: \.networkProxyPort, set: settings.setNetworkProxyPort),
                        format: .number
                    )
                }
            }

            Section("Hosts 与 DNS") {
                Toggle(
                    "使用内置 e-hentai Hosts",
                    isOn: binding(
                        get: \.networkBuiltInEHentaiHosts,
                        set: settings.setNetworkBuiltInEHentaiHosts
                    )
                )
                Toggle(
                    "使用内置 ex-hentai Hosts",
                    isOn: binding(
                        get: \.networkBuiltInExHentaiHosts,
                        set: settings.setNetworkBuiltInExHentaiHosts
                    )
                )
                Toggle(
                    "启用 DNS over HTTPS",
                    isOn: binding(get: \.networkUseDoH, set: settings.setNetworkUseDoH)
                )
                if settings.networkUseDoH {
                    TextField(
                        "DoH 地址",
                        text: binding(
                            get: \.networkDoHEndpoint,
                            set: settings.setNetworkDoHEndpoint
                        )
                    )
                    .autocorrectionDisabled()
                    Stepper(
                        value: binding(
                            get: \.networkDoHTimeout,
                            set: settings.setNetworkDoHTimeout
                        ),
                        in: 1...120
                    ) {
                        LabeledContent("DoH 超时", value: "\(settings.networkDoHTimeout) 秒")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("自定义 Hosts")
                    TextEditor(
                        text: binding(get: \.networkCustomHosts, set: settings.setNetworkCustomHosts)
                    )
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 90)
                    Text("每行填写 host=IP，也可以在行末使用 # 添加注释。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("兼容性") {
                Toggle(
                    "启用域名伪装",
                    isOn: binding(
                        get: \.networkDomainFronting,
                        set: settings.setNetworkDomainFronting
                    )
                )
                .disabled(true)
                Text("iOS URLSession 不支持域名伪装；EHNetworking 会安全回退到普通 HTTPS。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("校验并应用网络配置") {
                    Task {
                        do {
                            _ = try settings.makeNetworkConfiguration()
                            if let onApply {
                                validationSucceeded = await onApply()
                            } else {
                                validationSucceeded = true
                            }
                            validationMessage = validationSucceeded
                                ? "网络配置已应用。"
                                : "网络配置已保存，将在下次网络会话创建时应用。"
                        } catch {
                            validationSucceeded = false
                            validationMessage = message(for: error)
                        }
                    }
                }
                if let validationMessage {
                    Label(
                        validationMessage,
                        systemImage: validationSucceeded ? "checkmark.circle" : "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(validationSucceeded ? .green : .orange)
                }
            }
        }
        .navigationTitle("网络与高级")
    }

    private func message(for error: Error) -> String {
        guard let error = error as? SettingsValidationError else {
            return "网络配置无效，请检查输入内容。"
        }
        switch error {
        case let .invalidProxy(proxyError):
            switch proxyError {
            case .invalidHost: return "代理主机地址无效。"
            case .invalidPort: return "代理端口无效。"
            case .incompleteCredentials: return "代理认证信息不完整。"
            }
        case .invalidHostRules:
            return "自定义 Hosts 无效，请按 host=IP 格式填写。"
        case let .invalidDoH(dohError):
            switch dohError {
            case .invalidEndpoint: return "DoH 地址必须是有效的 HTTPS 地址。"
            case .invalidTimeout: return "DoH 超时时间无效。"
            }
        }
    }

    private func binding<Value>(
        get: KeyPath<AppSettingsStore, Value>,
        set: @escaping @MainActor (Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: get] },
            set: { value in
                Task { @MainActor in set(value) }
            }
        )
    }
}

private struct PlaceholderSettingsView: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        }
        .navigationTitle(title)
    }
}
