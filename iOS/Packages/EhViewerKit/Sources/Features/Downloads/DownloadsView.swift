import Domain
import DownloadCore
import ReaderCore
import SwiftUI

public enum DownloadStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case waiting
    case downloading
    case paused
    case finished
    case failed
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "全部状态"
        case .waiting: "等待中"
        case .downloading: "下载中"
        case .paused: "已暂停"
        case .finished: "已完成"
        case .failed: "失败"
        case .other: "其他"
        }
    }
}

public enum DownloadSortOption: String, CaseIterable, Identifiable, Sendable {
    case manual
    case recent
    case title
    case progress
    case size
    case status

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .manual: "手动顺序"
        case .recent: "最近添加"
        case .title: "标题"
        case .progress: "下载进度"
        case .size: "文件大小"
        case .status: "状态"
        }
    }

    public var systemImage: String {
        switch self {
        case .manual: "line.3.horizontal"
        case .recent: "clock"
        case .title: "textformat"
        case .progress: "chart.bar"
        case .size: "externaldrive"
        case .status: "circle.lefthalf.filled"
        }
    }
}

enum DownloadDisplayState: String, Sendable {
    case waiting
    case downloading
    case paused
    case finished
    case failed
    case other

    var title: String {
        switch self {
        case .waiting: "等待中"
        case .downloading: "下载中"
        case .paused: "已暂停"
        case .finished: "已完成"
        case .failed: "失败"
        case .other: "其他"
        }
    }

    var systemImage: String {
        switch self {
        case .waiting: "clock"
        case .downloading: "arrow.down.circle.fill"
        case .paused: "pause.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .other: "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .waiting, .paused: .orange
        case .downloading: .blue
        case .finished: .green
        case .failed: .red
        case .other: .secondary
        }
    }

    var filter: DownloadStatusFilter {
        switch self {
        case .waiting: .waiting
        case .downloading: .downloading
        case .paused: .paused
        case .finished: .finished
        case .failed: .failed
        case .other: .other
        }
    }
}

struct DownloadListItem: Identifiable, Equatable, Sendable {
    let info: DownloadInfo
    let snapshot: GalleryDownloadSnapshot?

    var id: Int64 { info.gid }

    var state: DownloadDisplayState {
        if let phase = snapshot?.phase {
            switch phase {
            case .queued: return .waiting
            case .downloading: return .downloading
            case .committing: return .downloading
            case .paused: return .paused
            case .finished: return .finished
            case .failed: return .failed
            }
        }
        switch info.state {
        case .waiting, .updating, .goToNew: return .waiting
        case .downloading: return .downloading
        case .none: return .paused
        case .finished: return .finished
        case .failed: return .failed
        case .invalid, .unknown: return .other
        }
    }

    var completedPages: Int {
        snapshot?.completedPages ?? max(info.finished, 0)
    }

    var totalPages: Int {
        snapshot?.totalPages ?? max(info.total, info.pages)
    }

    var receivedBytes: Int64 {
        snapshot?.receivedBytes ?? max(info.fileSize, 0)
    }

    var expectedBytes: Int64? { snapshot?.expectedBytes }

    var retryCount: Int { snapshot?.retryCount ?? 0 }

    var prefersOriginalImage: Bool {
        snapshot?.prefersOriginalImage ?? false
    }

    var isReaderSynchronized: Bool {
        snapshot?.isReaderSynchronized ?? false
    }

    var lastError: AppError? { snapshot?.lastError }

    var progress: Double {
        if let snapshot { return snapshot.fractionCompleted }
        guard totalPages > 0 else { return 0 }
        return min(1, max(0, Double(completedPages) / Double(totalPages)))
    }

    /// The persisted DOWNLOADS row intentionally contains only list metadata. The live download
    /// checkpoint owns the page count used to bootstrap ReaderCore, so prefer it when available.
    var galleryForReading: Gallery {
        var gallery = snapshot?.gallery ?? info.gallery
        if gallery.token?.isEmpty != false { gallery.token = info.token }
        if gallery.title?.isEmpty != false { gallery.title = info.title }
        if gallery.titleJpn?.isEmpty != false { gallery.titleJpn = info.titleJpn }
        gallery.pages = max(gallery.pages, totalPages)
        return gallery
    }

    var searchableText: String {
        [
            String(id),
            info.title ?? "",
            info.titleJpn ?? "",
            info.uploader ?? "",
            info.label ?? "",
            (info.simpleTags ?? []).joined(separator: " "),
            (info.gallery.tgList ?? []).joined(separator: " ")
        ].joined(separator: " ")
    }
}

@MainActor
public final class DownloadManagementViewModel: ObservableObject {
    @Published public private(set) var downloads: [DownloadInfo] = []
    @Published public private(set) var labels: [DownloadLabelRecord] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var error: AppError?
    @Published public private(set) var currentPage = 0
    @Published public private(set) var localTagSearchQuery = ""
    @Published public private(set) var localTagMatches: Set<Int64>?
    @Published public private(set) var isSearchingLocalTags = false
    @Published public private(set) var localTagUpdate: LocalTagUpdateSnapshot?

    @Published public var searchText = "" { didSet { resetPage() } }
    @Published public var statusFilter: DownloadStatusFilter = .all { didSet { resetPage() } }
    @Published public var categoryFilters: Set<Int> = [] { didSet { resetPage() } }
    @Published public var labelFilter: String? { didSet { resetPage() } }
    @Published public var sortOption: DownloadSortOption = .manual { didSet { resetPage() } }

    public let pageSize: Int

    private let repository: any DownloadRepository
    private let controller: any GalleryDownloadControlling
    private let localTagRepository: any LocalGalleryTagRepository
    private let localTagMaintenance: any LocalTagMaintenanceControlling
    private var snapshotsByID: [Int64: GalleryDownloadSnapshot] = [:]
    private var hasLoaded = false
    private var updatesTask: Task<Void, Never>?
    private var localTagUpdatesTask: Task<Void, Never>?

    public init(
        repository: any DownloadRepository,
        controller: any GalleryDownloadControlling,
        localTagRepository: any LocalGalleryTagRepository,
        localTagMaintenance: any LocalTagMaintenanceControlling,
        pageSize: Int = 20
    ) {
        self.repository = repository
        self.controller = controller
        self.localTagRepository = localTagRepository
        self.localTagMaintenance = localTagMaintenance
        self.pageSize = max(1, pageSize)
    }

    deinit {
        updatesTask?.cancel()
        localTagUpdatesTask?.cancel()
    }

    var filteredItems: [DownloadListItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = allItems.filter { item in
            let matchesQuery = query.isEmpty || item.searchableText.localizedCaseInsensitiveContains(query)
            let matchesLocalTags = localTagMatches?.contains(item.id) ?? true
            let matchesStatus = statusFilter == .all || item.state.filter == statusFilter
            let matchesCategory = categoryFilters.isEmpty || categoryFilters.contains(item.info.category)
            let matchesLabel = labelFilter == nil || item.info.label == labelFilter
            return matchesQuery && matchesLocalTags && matchesStatus && matchesCategory && matchesLabel
        }

        switch sortOption {
        case .manual:
            return filtered
        case .recent:
            return filtered.sorted { lhs, rhs in
                if lhs.info.time != rhs.info.time { return lhs.info.time > rhs.info.time }
                return lhs.id > rhs.id
            }
        case .title:
            return filtered.sorted {
                let left = $0.info.title ?? $0.info.titleJpn ?? ""
                let right = $1.info.title ?? $1.info.titleJpn ?? ""
                let result = left.localizedCaseInsensitiveCompare(right)
                return result == .orderedSame ? $0.id < $1.id : result == .orderedAscending
            }
        case .progress:
            return filtered.sorted {
                if $0.progress != $1.progress { return $0.progress > $1.progress }
                return $0.id > $1.id
            }
        case .size:
            return filtered.sorted {
                if $0.receivedBytes != $1.receivedBytes { return $0.receivedBytes > $1.receivedBytes }
                return $0.id > $1.id
            }
        case .status:
            return filtered.sorted {
                let left = Self.statusRank($0.state)
                let right = Self.statusRank($1.state)
                if left != right { return left < right }
                return $0.id > $1.id
            }
        }
    }

    var pageItems: [DownloadListItem] {
        let start = currentPage * pageSize
        guard start < filteredItems.count else { return [] }
        return Array(filteredItems.dropFirst(start).prefix(pageSize))
    }

    var totalPages: Int {
        max(1, (filteredItems.count + pageSize - 1) / pageSize)
    }

    var hasPagination: Bool { filteredItems.count > pageSize }

    var canGoPrevious: Bool { currentPage > 0 }

    var canGoNext: Bool { currentPage + 1 < totalPages }

    var canReorder: Bool {
        currentPage == 0
            && sortOption == .manual
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && localTagMatches == nil
            && statusFilter == .all
            && categoryFilters.isEmpty
            && labelFilter == nil
    }

    var activeFilterCount: Int {
        (statusFilter == .all ? 0 : 1)
            + (categoryFilters.isEmpty ? 0 : 1)
            + (labelFilter == nil ? 0 : 1)
            + (localTagMatches == nil ? 0 : 1)
    }

    var pageDescription: String {
        guard !filteredItems.isEmpty else { return "0 个结果" }
        return "第 \(currentPage + 1) / \(totalPages) 页，共 \(filteredItems.count) 项"
    }

    public func start() async {
        await loadIfNeeded()
        guard updatesTask == nil else { return }
        let controller = self.controller
        updatesTask = Task { @MainActor [weak self] in
            let updates = await controller.updates()
            for await values in updates {
                guard !Task.isCancelled else { return }
                self?.applySnapshots(values)
            }
        }
        if localTagUpdatesTask == nil {
            let maintenance = self.localTagMaintenance
            localTagUpdatesTask = Task { @MainActor [weak self] in
                let updates = await maintenance.updates()
                for await snapshot in updates {
                    guard !Task.isCancelled else { return }
                    self?.localTagUpdate = snapshot
                }
            }
        }
        await localTagMaintenance.prepareIndex()
    }

    public func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await reload()
    }

    public func reload() async {
        isLoading = true
        error = nil
        do {
            let records = try await repository.downloads(state: nil, label: nil)
            let loadedLabels = try await repository.downloadLabels()
            let snapshots = await controller.snapshots()
            downloads = records
            labels = loadedLabels.sorted { lhs, rhs in
                lhs.time == rhs.time ? lhs.label < rhs.label : lhs.time < rhs.time
            }
            snapshotsByID = [:]
            applySnapshots(snapshots)
            hasLoaded = true
            clampPage()
        } catch {
            self.error = Self.map(error)
        }
        isLoading = false
    }

    public func clearError() {
        error = nil
    }

    public func clearFilters() {
        searchText = ""
        clearLocalTagSearch()
        statusFilter = .all
        categoryFilters = []
        labelFilter = nil
    }

    @discardableResult
    public func searchLocalTags(_ rawQuery: String) async -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            clearLocalTagSearch()
            return true
        }
        isSearchingLocalTags = true
        error = nil
        defer { isSearchingLocalTags = false }
        do {
            localTagMatches = try await localTagRepository.searchLocalTags(query)
            localTagSearchQuery = query
            resetPage()
            return true
        } catch {
            self.error = Self.map(error)
            return false
        }
    }

    public func clearLocalTagSearch() {
        localTagSearchQuery = ""
        localTagMatches = nil
        resetPage()
    }

    public func startLocalTagUpdate(mode: LocalTagUpdateMode) async {
        await performLocalTagUpdate { try await self.localTagMaintenance.start(mode: mode) }
    }

    public func resumeLocalTagUpdate() async {
        await performLocalTagUpdate { try await self.localTagMaintenance.resume() }
    }

    public func pauseLocalTagUpdate() async {
        await localTagMaintenance.pause()
    }

    public func terminateLocalTagUpdate() async {
        await localTagMaintenance.terminate()
    }

    public func previousPage() {
        currentPage = max(0, currentPage - 1)
    }

    public func nextPage() {
        currentPage = min(totalPages - 1, currentPage + 1)
    }

    public func goToPage(_ page: Int) {
        currentPage = min(max(0, page), totalPages - 1)
    }

    public func pause(ids: Set<Int64>) async {
        for id in ids { await controller.pause(gid: id) }
    }

    public func resume(ids: Set<Int64>) async {
        await perform(ids: ids) { id in try await self.controller.resume(gid: id) }
    }

    public func retry(ids: Set<Int64>) async {
        await perform(ids: ids) { id in try await self.controller.retry(gid: id) }
    }

    public func delete(ids: Set<Int64>) async {
        guard !ids.isEmpty else { return }
        var firstError: AppError?
        for id in ids {
            do {
                try await controller.delete(gid: id)
            } catch {
                firstError = firstError ?? Self.map(error)
            }
        }
        if let firstError {
            error = firstError
            return
        }
        downloads.removeAll { ids.contains($0.gid) }
        for id in ids { snapshotsByID.removeValue(forKey: id) }
        clampPage()
    }

    public func setLabel(_ label: String?, for ids: Set<Int64>) async {
        guard !ids.isEmpty else { return }
        do {
            for index in downloads.indices where ids.contains(downloads[index].gid) {
                var record = downloads[index]
                record.label = label
                try await repository.upsertDownload(record)
                downloads[index] = record
            }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func addLabel(_ rawLabel: String) async {
        do {
            let now = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
            let record = try await repository.addDownloadLabel(rawLabel, time: now)
            labels.append(record)
            labels.sort { $0.time == $1.time ? $0.label < $1.label : $0.time < $1.time }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func renameLabel(_ label: DownloadLabelRecord, to rawName: String) async {
        guard let id = label.id else { return }
        do {
            try await repository.renameDownloadLabel(id: id, to: rawName)
            let normalized = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            for index in downloads.indices where downloads[index].label == label.label {
                downloads[index].label = normalized
            }
            if labelFilter == label.label { labelFilter = normalized }
            if let index = labels.firstIndex(where: { $0.id == id }) {
                labels[index].label = normalized
            }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func deleteLabel(_ label: DownloadLabelRecord) async {
        guard let id = label.id else { return }
        do {
            try await repository.deleteDownloadLabel(id: id, movingDownloadsTo: nil)
            labels.removeAll { $0.id == id }
            for index in downloads.indices where downloads[index].label == label.label {
                downloads[index].label = nil
            }
            if labelFilter == label.label { labelFilter = nil }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func move(from offsets: IndexSet, to destination: Int) {
        guard canReorder, offsets.count == 1, let source = offsets.first else { return }
        let items = pageItems
        guard items.indices.contains(source), let sourceIndex = downloads.firstIndex(where: {
            $0.gid == items[source].id
        }) else { return }

        var updated = downloads
        let moved = updated.remove(at: sourceIndex)
        let targetIndex = min(max(destination, 0), updated.count)
        updated.insert(moved, at: targetIndex)
        downloads = updated

        let repository = self.repository
        Task { @MainActor [weak self] in
            do {
                try await repository.moveDownload(from: sourceIndex, to: targetIndex)
            } catch {
                self?.error = Self.map(error)
                await self?.reload()
            }
        }
    }

    private var allItems: [DownloadListItem] {
        var records = downloads
        let known = Set(records.map(\.gid))
        records.append(contentsOf: snapshotsByID.values
            .filter { !known.contains($0.id) }
            .map { DownloadInfo(gallery: $0.gallery, state: Self.infoState(for: $0.phase)) })
        return records.map { DownloadListItem(info: $0, snapshot: snapshotsByID[$0.gid]) }
    }

    private func applySnapshots(_ snapshots: [GalleryDownloadSnapshot]) {
        snapshotsByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
        let known = Set(downloads.map(\.gid))
        for snapshot in snapshots where !known.contains(snapshot.id) {
            downloads.append(
                DownloadInfo(gallery: snapshot.gallery, state: Self.infoState(for: snapshot.phase))
            )
        }
        clampPage()
    }

    private func resetPage() {
        currentPage = 0
    }

    private func clampPage() {
        currentPage = min(currentPage, totalPages - 1)
    }

    private func perform(
        ids: Set<Int64>,
        operation: @escaping @Sendable (Int64) async throws -> Void
    ) async {
        guard !ids.isEmpty else { return }
        for id in ids {
            do {
                try await operation(id)
            } catch {
                self.error = Self.map(error)
                return
            }
        }
    }

    private func performLocalTagUpdate(
        _ operation: @escaping @Sendable () async throws -> Void
    ) async {
        do {
            try await operation()
        } catch {
            self.error = Self.map(error)
        }
    }

    private static func infoState(for phase: GalleryDownloadPhase) -> DownloadInfo.State {
        switch phase {
        case .queued: .waiting
        case .downloading: .downloading
        case .committing: .updating
        case .paused: .none
        case .finished: .finished
        case .failed: .failed
        }
    }

    private static func statusRank(_ state: DownloadDisplayState) -> Int {
        switch state {
        case .downloading: 0
        case .waiting: 1
        case .paused: 2
        case .failed: 3
        case .finished: 4
        case .other: 5
        }
    }

    private static func map(_ error: any Error) -> AppError {
        if let error = error as? AppError { return error }
        if error is CancellationError { return .cancelled }
        return .database(.unavailable)
    }
}

public struct DownloadsView: View {
    private enum SectionSelection: String, CaseIterable, Identifiable {
        case queue
        case imports

        var id: String { rawValue }
        var title: String { self == .queue ? "下载任务" : "本地导入" }
    }

    private let localGalleryLibrary: any LocalGalleryLibrary
    private let maintenance: any DownloadMaintenanceControlling
    private let readerConfiguration: ReaderConfiguration
    private let onOpenGallery: (Gallery) -> Void
    private let onRead: (Gallery) -> Void
    @Binding private var pendingArchiveURL: URL?

    @StateObject private var viewModel: DownloadManagementViewModel
    @State private var selection = SectionSelection.queue
    @State private var selectedIDs: Set<Int64> = []
    @State private var isSelectionMode = false
    @State private var isReordering = false
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif
    @State private var showingCategoryFilter = false
    @State private var showingLabelManagement = false
    @State private var showingLocalTagSearch = false
    @State private var showingLocalTagUpdate = false
    @State private var showingDownloadMaintenance = false
    @State private var pendingDeleteIDs: Set<Int64> = []

    public init(
        repository: any DownloadRepository,
        controller: any GalleryDownloadControlling,
        maintenance: any DownloadMaintenanceControlling,
        localTagRepository: any LocalGalleryTagRepository,
        localTagMaintenance: any LocalTagMaintenanceControlling,
        localGalleryLibrary: any LocalGalleryLibrary,
        readerConfiguration: ReaderConfiguration,
        onOpenGallery: @escaping (Gallery) -> Void = { _ in },
        onRead: @escaping (Gallery) -> Void = { _ in },
        pendingArchiveURL: Binding<URL?> = .constant(nil)
    ) {
        _viewModel = StateObject(wrappedValue: DownloadManagementViewModel(
            repository: repository,
            controller: controller,
            localTagRepository: localTagRepository,
            localTagMaintenance: localTagMaintenance
        ))
        self.maintenance = maintenance
        self.localGalleryLibrary = localGalleryLibrary
        self.readerConfiguration = readerConfiguration
        self.onOpenGallery = onOpenGallery
        self.onRead = onRead
        _pendingArchiveURL = pendingArchiveURL
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("下载内容", selection: $selection) {
                ForEach(SectionSelection.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            switch selection {
            case .queue:
                queueContent
            case .imports:
                ArchiveDocumentImporterView(
                    library: localGalleryLibrary,
                    configuration: readerConfiguration,
                    pendingURL: $pendingArchiveURL
                )
            }
        }
        .navigationTitle("下载")
        .searchable(
            text: $viewModel.searchText,
            prompt: "搜索标题、上传者、标签或 GID"
        )
        .toolbar { toolbarContent }
        #if os(iOS)
        .environment(\.editMode, $editMode)
        #endif
        .task { await viewModel.start() }
        .onChange(of: pendingArchiveURL) { _, value in
            if value != nil { selection = .imports }
        }
        .onChange(of: viewModel.canReorder) { _, canReorder in
            if !canReorder {
                isReordering = false
                #if os(iOS)
                editMode = .inactive
                #endif
            }
        }
        .sheet(isPresented: $showingCategoryFilter) {
            DownloadCategoryFilterSheet(selection: $viewModel.categoryFilters)
        }
        .sheet(isPresented: $showingLabelManagement) {
            DownloadLabelManagementSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingLocalTagSearch) {
            LocalTagSearchSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingLocalTagUpdate) {
            LocalTagUpdateView(viewModel: viewModel)
        }
        .sheet(isPresented: $showingDownloadMaintenance, onDismiss: {
            Task { await viewModel.reload() }
        }) {
            DownloadMaintenanceView(controller: maintenance)
        }
        .alert("下载操作失败", isPresented: errorBinding) {
            Button("好", role: .cancel) { viewModel.clearError() }
        } message: {
            Text(viewModel.error.map { ErrorPresenter.presentation(for: $0).message } ?? "请稍后重试。")
        }
        .alert("删除下载", isPresented: deleteBinding) {
            Button("取消", role: .cancel) { pendingDeleteIDs.removeAll() }
            Button("删除", role: .destructive) {
                let ids = pendingDeleteIDs
                pendingDeleteIDs.removeAll()
                Task { await viewModel.delete(ids: ids) }
            }
        } message: {
            Text(pendingDeleteIDs.count > 1
                ? "将删除选中的 \(pendingDeleteIDs.count) 个下载及其本地文件；NAS 原图会移入 DEL，离线时自动排队。"
                : "将删除这个下载及其本地文件；NAS 原图会移入 DEL，离线时自动排队。")
        }
    }

    @ViewBuilder
    private var queueContent: some View {
        if viewModel.isLoading && viewModel.downloads.isEmpty {
            ProgressView("正在加载下载列表…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                filterSummary
                if viewModel.filteredItems.isEmpty {
                    ContentUnavailableView {
                        Label(
                            viewModel.downloads.isEmpty ? "暂无下载任务" : "没有匹配的下载",
                            systemImage: viewModel.downloads.isEmpty
                                ? "arrow.down.circle"
                                : "line.3.horizontal.decrease.circle"
                        )
                    } description: {
                        Text(viewModel.downloads.isEmpty
                            ? "在图库详情页点击“下载图库”，任务会出现在这里。"
                            : "尝试调整筛选条件或搜索关键词。")
                    } actions: {
                        if !viewModel.downloads.isEmpty && viewModel.activeFilterCount > 0 {
                            Button("清除筛选", action: viewModel.clearFilters)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    downloadList
                }
            }
        }
    }

    private var downloadList: some View {
        List {
            ForEach(viewModel.pageItems) { item in
                DownloadManagementRow(
                    item: item,
                    labels: viewModel.labels,
                    isSelectionMode: isSelectionMode,
                    isSelected: selectedIDs.contains(item.id),
                    isReordering: isReordering,
                    onToggleSelection: { toggleSelection(item.id) },
                    onOpenGallery: { onOpenGallery(item.galleryForReading) },
                    onRead: { onRead(item.galleryForReading) },
                    onSetLabel: { label in
                        Task { await viewModel.setLabel(label, for: [item.id]) }
                    }
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("删除", systemImage: "trash", role: .destructive) {
                        pendingDeleteIDs = [item.id]
                    }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    rowAction(for: item)
                }
            }
            .onMove { offsets, destination in
                guard !isSelectionMode, isReordering else { return }
                viewModel.move(from: offsets, to: destination)
            }

            if viewModel.hasPagination {
                Section {
                    paginationFooter
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .refreshable { await viewModel.reload() }
    }

    @ViewBuilder
    private func rowAction(for item: DownloadListItem) -> some View {
        switch item.state {
        case .waiting, .downloading:
            Button("暂停", systemImage: "pause.fill") {
                Task { await viewModel.pause(ids: [item.id]) }
            }
            .tint(.orange)
        case .paused:
            Button("继续", systemImage: "play.fill") {
                Task { await viewModel.resume(ids: [item.id]) }
            }
            .tint(.blue)
        case .failed:
            Button("重试", systemImage: "arrow.clockwise") {
                Task { await viewModel.retry(ids: [item.id]) }
            }
            .tint(.blue)
        case .finished, .other:
            EmptyView()
        }
    }

    private var filterSummary: some View {
        Group {
            if viewModel.activeFilterCount > 0 || !viewModel.searchText.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text(viewModel.pageDescription)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        if !viewModel.searchText.isEmpty {
                            FilterChip(title: "搜索：\(viewModel.searchText)") {
                                viewModel.searchText = ""
                            }
                        }
                        if !viewModel.localTagSearchQuery.isEmpty {
                            FilterChip(title: "本地标签：\(viewModel.localTagSearchQuery)") {
                                viewModel.clearLocalTagSearch()
                            }
                        }
                        if viewModel.statusFilter != .all {
                            FilterChip(title: viewModel.statusFilter.title) {
                                viewModel.statusFilter = .all
                            }
                        }
                        if !viewModel.categoryFilters.isEmpty {
                            FilterChip(title: "分类 \(viewModel.categoryFilters.count) 项") {
                                viewModel.categoryFilters = []
                            }
                        }
                        if let label = viewModel.labelFilter {
                            FilterChip(title: "标签：\(label)") {
                                viewModel.labelFilter = nil
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .background(.thinMaterial)
            }
        }
    }

    private var paginationFooter: some View {
        HStack {
            Button("上一页", systemImage: "chevron.left") {
                viewModel.previousPage()
            }
            .disabled(!viewModel.canGoPrevious)

            Spacer()
            Text(viewModel.pageDescription)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()

            Button("下一页", systemImage: "chevron.right") {
                viewModel.nextPage()
            }
            .labelStyle(.iconOnly)
            .disabled(!viewModel.canGoNext)
        }
        .padding(.vertical, 4)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            if selection == .queue {
                if isSelectionMode {
                    batchActions
                    Button("完成") {
                        isSelectionMode = false
                        selectedIDs.removeAll()
                    }
                } else {
                    filterMenu
                    sortMenu
                    Menu("本地标签", systemImage: "tag.square") {
                        Button("搜索本地标签", systemImage: "magnifyingglass") {
                            showingLocalTagSearch = true
                        }
                        Button("更新旧下载标签", systemImage: "arrow.triangle.2.circlepath") {
                            showingLocalTagUpdate = true
                        }
                    }
                    Button("下载维护", systemImage: "wrench.and.screwdriver") {
                        showingDownloadMaintenance = true
                    }
                    Button("标签管理", systemImage: "tag") {
                        showingLabelManagement = true
                    }
                    Button("选择", systemImage: "checklist") {
                        isSelectionMode = true
                        isReordering = false
                        #if os(iOS)
                        editMode = .inactive
                        #endif
                    }
                    if viewModel.canReorder {
                        Button(
                            isReordering ? "完成排序" : "调整顺序",
                            systemImage: isReordering ? "checkmark" : "arrow.up.arrow.down"
                        ) {
                            isReordering.toggle()
                            #if os(iOS)
                            editMode = isReordering ? .active : .inactive
                            #endif
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var filterMenu: some View {
        Menu("筛选", systemImage: "line.3.horizontal.decrease.circle") {
            Menu("状态") {
                ForEach(DownloadStatusFilter.allCases) { filter in
                    Button {
                        viewModel.statusFilter = filter
                    } label: {
                        if viewModel.statusFilter == filter {
                            Label(filter.title, systemImage: "checkmark")
                        } else {
                            Text(filter.title)
                        }
                    }
                }
            }
            Button("分类", systemImage: "square.grid.2x2") {
                showingCategoryFilter = true
            }
            Menu("标签", systemImage: "tag") {
                Button("全部标签") { viewModel.labelFilter = nil }
                if !viewModel.labels.isEmpty { Divider() }
                ForEach(viewModel.labels, id: \.label) { label in
                    Button {
                        viewModel.labelFilter = label.label
                    } label: {
                        if viewModel.labelFilter == label.label {
                            Label(label.label, systemImage: "checkmark")
                        } else {
                            Text(label.label)
                        }
                    }
                }
            }
            if viewModel.activeFilterCount > 0 {
                Divider()
                Button("清除筛选", systemImage: "xmark.circle") {
                    viewModel.clearFilters()
                }
            }
        }
    }

    @ViewBuilder
    private var sortMenu: some View {
        Menu("排序", systemImage: "arrow.up.arrow.down") {
            Picker("排序方式", selection: $viewModel.sortOption) {
                ForEach(DownloadSortOption.allCases) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option)
                }
            }
        }
    }

    @ViewBuilder
    private var batchActions: some View {
        Menu("批量操作", systemImage: "ellipsis.circle") {
            Button("暂停选中", systemImage: "pause.fill") {
                Task { await viewModel.pause(ids: selectedIDs) }
            }
            .disabled(selectedIDs.isEmpty)
            Button("恢复选中", systemImage: "play.fill") {
                Task { await viewModel.resume(ids: selectedIDs) }
            }
            .disabled(selectedIDs.isEmpty)
            Menu("设置标签", systemImage: "tag") {
                Button("不设置标签") {
                    Task { await viewModel.setLabel(nil, for: selectedIDs) }
                }
                ForEach(viewModel.labels, id: \.label) { label in
                    Button(label.label) {
                        Task { await viewModel.setLabel(label.label, for: selectedIDs) }
                    }
                }
            }
            .disabled(selectedIDs.isEmpty)
            Divider()
            Button("删除选中", systemImage: "trash", role: .destructive) {
                pendingDeleteIDs = selectedIDs
            }
            .disabled(selectedIDs.isEmpty)
        }
    }

    private func toggleSelection(_ id: Int64) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.error != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { !pendingDeleteIDs.isEmpty },
            set: { if !$0 { pendingDeleteIDs.removeAll() } }
        )
    }
}

private struct DownloadManagementRow: View {
    let item: DownloadListItem
    let labels: [DownloadLabelRecord]
    let isSelectionMode: Bool
    let isSelected: Bool
    let isReordering: Bool
    let onToggleSelection: () -> Void
    let onOpenGallery: () -> Void
    let onRead: () -> Void
    let onSetLabel: (String?) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isSelectionMode {
                Button(action: onToggleSelection) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 3)
            }

            Button(action: thumbnailAction) {
                thumbnail
            }
            .buttonStyle(.plain)
            .disabled(isReordering)
            .accessibilityLabel(isSelectionMode ? "选择图库" : "打开图库详情")
            .accessibilityHint(isSelectionMode ? "切换这个下载的选择状态" : "进入图库信息页面")

            Button(action: contentAction) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: item.state.systemImage)
                            .foregroundStyle(item.state.color)
                        Text(item.info.title ?? item.info.titleJpn ?? "图库 #\(item.id)")
                            .font(.headline)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Text(item.state.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(item.state.color)
                    }

                    ProgressView(value: item.progress)
                        .tint(item.state.color)

                    metadata

                    if !item.info.label.isNilOrEmpty || !displayTags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                if let label = item.info.label, !label.isEmpty {
                                    tagChip(label, systemImage: "tag.fill")
                                }
                                ForEach(displayTags.prefix(3), id: \.self) { tag in
                                    tagChip(tag)
                                }
                            }
                        }
                        .scrollClipDisabled()
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isReordering)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityLabel(isSelectionMode ? "选择图库" : "阅读图库")
            .accessibilityHint(isSelectionMode ? "切换这个下载的选择状态" : "打开本地阅读器")

            Menu {
                Button("不设置标签") { onSetLabel(nil) }
                if !labels.isEmpty { Divider() }
                ForEach(labels, id: \.label) { label in
                    Button(label.label) { onSetLabel(label.label) }
                }
            } label: {
                Image(systemName: "tag")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("设置标签")
        }
        .padding(.vertical, 7)
    }

    private func thumbnailAction() {
        if isSelectionMode {
            onToggleSelection()
        } else if !isReordering {
            onOpenGallery()
        }
    }

    private func contentAction() {
        if isSelectionMode {
            onToggleSelection()
        } else if !isReordering {
            onRead()
        }
    }

    @ViewBuilder
    private var metadata: some View {
        HStack(spacing: 8) {
            Text(DownloadCategoryPresentation.title(for: item.info.category))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    DownloadCategoryPresentation.color(for: item.info.category),
                    in: Capsule()
                )

            Text("\(item.completedPages) / \(item.totalPages) 页")
            if item.receivedBytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: item.receivedBytes, countStyle: .file))
            }
            if item.retryCount > 0 {
                Label("重试 \(item.retryCount)", systemImage: "arrow.clockwise")
            }
            if item.isReaderSynchronized {
                Label("阅读保存", systemImage: "book.pages")
            }
            Spacer(minLength: 2)
            if item.prefersOriginalImage {
                Text("原图")
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)

        if let error = item.lastError, item.state == .failed {
            Text(ErrorPresenter.presentation(for: error).message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    private var displayTags: [String] {
        item.info.simpleTags ?? item.info.gallery.tgList ?? []
    }

    private var thumbnail: some View {
        Group {
            if let value = item.info.thumb, let url = URL(string: value) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .empty:
                        placeholder.overlay { ProgressView() }
                    case let .success(image):
                        image.resizable().scaledToFill()
                    case .failure:
                        placeholder
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: 62, height: 82)
        .clipped()
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            Image(systemName: "photo.on.rectangle.angled")
                .foregroundStyle(.secondary)
        }
    }

    private func tagChip(_ title: String, systemImage: String? = nil) -> some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            Text(title).lineLimit(1)
        }
        .font(.caption2)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}

private struct FilterChip: View {
    let title: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除筛选条件")
        }
        .font(.caption)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}

private struct DownloadCategoryFilterSheet: View {
    @Binding var selection: Set<Int>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("全部分类", isOn: allCategoriesBinding)
                }
                Section("分类") {
                    ForEach(GalleryCategory.allCases, id: \.rawValue) { category in
                        Toggle(
                            DownloadCategoryPresentation.title(for: category.rawValue),
                            isOn: binding(for: category.rawValue)
                        )
                    }
                }
            }
            .navigationTitle("分类筛选")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var allCategoriesBinding: Binding<Bool> {
        Binding(
            get: { selection.isEmpty },
            set: { isAll in
                selection = isAll ? [] : Set(GalleryCategory.allCases.map(\.rawValue))
            }
        )
    }

    private func binding(for category: Int) -> Binding<Bool> {
        Binding(
            get: { selection.isEmpty || selection.contains(category) },
            set: { selected in
                if selection.isEmpty {
                    selection = Set(GalleryCategory.allCases.map(\.rawValue))
                }
                if selected {
                    selection.insert(category)
                } else {
                    selection.remove(category)
                }
                if selection.count == GalleryCategory.allCases.count {
                    selection.removeAll()
                }
            }
        )
    }
}

private struct DownloadLabelManagementSheet: View {
    @ObservedObject var viewModel: DownloadManagementViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var newLabel = ""
    @State private var labelToRename: DownloadLabelRecord?
    @State private var renameText = ""
    @State private var labelToDelete: DownloadLabelRecord?

    var body: some View {
        NavigationStack {
            List {
                Section("新建标签") {
                    HStack {
                        TextField("例如：待读、收藏", text: $newLabel)
                        Button("添加") {
                            let value = newLabel
                            newLabel = ""
                            Task { await viewModel.addLabel(value) }
                        }
                        .disabled(newLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("已有标签") {
                    if viewModel.labels.isEmpty {
                        Text("还没有标签")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.labels, id: \.label) { label in
                            Label(label.label, systemImage: "tag")
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("删除", systemImage: "trash", role: .destructive) {
                                        labelToDelete = label
                                    }
                                    Button("重命名", systemImage: "pencil") {
                                        labelToRename = label
                                        renameText = label.label
                                    }
                                    .tint(.blue)
                                }
                        }
                    }
                }
            }
            .navigationTitle("下载标签")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重命名标签", isPresented: renameBinding) {
                TextField("标签名称", text: $renameText)
                Button("取消", role: .cancel) { labelToRename = nil }
                Button("保存") {
                    guard let label = labelToRename else { return }
                    let name = renameText
                    labelToRename = nil
                    Task { await viewModel.renameLabel(label, to: name) }
                }
            }
            .alert("删除标签", isPresented: deleteBinding) {
                Button("取消", role: .cancel) { labelToDelete = nil }
                Button("删除", role: .destructive) {
                    guard let label = labelToDelete else { return }
                    labelToDelete = nil
                    Task { await viewModel.deleteLabel(label) }
                }
            } message: {
                Text("删除标签不会删除下载，只会移除这些下载上的标签。")
            }
        }
    }

    private var renameBinding: Binding<Bool> {
        Binding(
            get: { labelToRename != nil },
            set: { if !$0 { labelToRename = nil } }
        )
    }

    private var deleteBinding: Binding<Bool> {
        Binding(
            get: { labelToDelete != nil },
            set: { if !$0 { labelToDelete = nil } }
        )
    }
}

private enum DownloadCategoryPresentation {
    static func title(for value: Int) -> String {
        switch value {
        case GalleryCategory.misc.rawValue: "其他"
        case GalleryCategory.doujinshi.rawValue: "同人志"
        case GalleryCategory.manga.rawValue: "漫画"
        case GalleryCategory.artistCG.rawValue: "画师 CG"
        case GalleryCategory.gameCG.rawValue: "游戏 CG"
        case GalleryCategory.imageSet.rawValue: "图集"
        case GalleryCategory.cosplay.rawValue: "Cosplay"
        case GalleryCategory.asianPorn.rawValue: "亚洲写真"
        case GalleryCategory.nonH.rawValue: "非 H"
        case GalleryCategory.western.rawValue: "西方"
        default: "未知分类"
        }
    }

    static func color(for value: Int) -> Color {
        switch value {
        case GalleryCategory.doujinshi.rawValue: .red
        case GalleryCategory.manga.rawValue: .orange
        case GalleryCategory.artistCG.rawValue: .yellow
        case GalleryCategory.gameCG.rawValue: .green
        case GalleryCategory.imageSet.rawValue: .cyan
        case GalleryCategory.cosplay.rawValue: .blue
        case GalleryCategory.asianPorn.rawValue: .indigo
        case GalleryCategory.nonH.rawValue: .mint
        case GalleryCategory.western.rawValue: .purple
        default: .gray
        }
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool { self?.isEmpty != false }
}
