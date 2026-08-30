import Domain
import Foundation
import SwiftUI

public enum LocalLibrarySection: String, CaseIterable, Identifiable, Sendable {
    case favorites
    case bookmarks
    case history

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .favorites: "本地收藏"
        case .bookmarks: "书签"
        case .history: "历史"
        }
    }

    public var systemImage: String {
        switch self {
        case .favorites: "star.fill"
        case .bookmarks: "bookmark.fill"
        case .history: "clock.fill"
        }
    }

    public var supportsEditing: Bool {
        self != .history
    }
}

public enum LocalGalleryRecord: Identifiable, Equatable, Sendable {
    case favorite(LocalFavoriteRecord)
    case bookmark(BookmarkRecord)
    case history(HistoryRecord)

    public var id: String {
        section.rawValue + "-" + String(gid)
    }

    public var section: LocalLibrarySection {
        switch self {
        case .favorite: .favorites
        case .bookmark: .bookmarks
        case .history: .history
        }
    }

    public var gid: Int64 {
        switch self {
        case let .favorite(record): record.gid
        case let .bookmark(record): record.gid
        case let .history(record): record.gid
        }
    }

    public var gallery: Gallery {
        switch self {
        case let .favorite(record): record.gallery
        case let .bookmark(record): record.gallery
        case let .history(record): record.gallery
        }
    }

    public var bookmarkPage: Int? {
        if case let .bookmark(record) = self {
            return record.page
        }
        return nil
    }

    public var time: Int64 {
        switch self {
        case let .favorite(record): record.time
        case let .bookmark(record): record.time
        case let .history(record): record.time
        }
    }

    public var searchableText: String {
        var values = [
            String(gid),
            gallery.title ?? "",
            gallery.titleJpn ?? "",
            gallery.uploader ?? ""
        ]
        values.append(contentsOf: gallery.simpleTags ?? [])
        values.append(contentsOf: gallery.tgList ?? [])
        return values.joined(separator: " ")
    }

    public var date: Date {
        let seconds = time > 10_000_000_000 ? Double(time) / 1_000 : Double(time)
        return Date(timeIntervalSince1970: seconds)
    }
}

@MainActor
public final class LocalLibraryViewModel: ObservableObject {
    @Published public private(set) var records: [LocalGalleryRecord] = []
    @Published public var searchText = ""
    @Published public private(set) var isLoading = false
    @Published public private(set) var error: AppError?

    public let section: LocalLibrarySection
    private let repository: any LibraryRepository
    private var hasLoaded = false

    public init(section: LocalLibrarySection, repository: any LibraryRepository) {
        self.section = section
        self.repository = repository
    }

    public var filteredRecords: [LocalGalleryRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return records }
        return records.filter {
            $0.searchableText.localizedCaseInsensitiveContains(query)
        }
    }

    public func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await reload()
    }

    public func reload() async {
        isLoading = true
        error = nil
        do {
            records = try await loadRecords()
            hasLoaded = true
        } catch {
            self.error = Self.map(error)
        }
        isLoading = false
    }

    public func clearError() {
        error = nil
    }

    public func delete(_ record: LocalGalleryRecord) async {
        do {
            let didDelete: Bool
            switch record {
            case let .favorite(value):
                didDelete = try await repository.deleteLocalFavorite(gid: value.gid)
            case let .bookmark(value):
                didDelete = try await repository.deleteBookmark(gid: value.gid)
            case let .history(value):
                didDelete = try await repository.deleteHistory(gid: value.gid)
            }
            if didDelete {
                records.removeAll { $0.id == record.id }
            }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func clear() async {
        guard !records.isEmpty else { return }
        do {
            if section == .history {
                try await repository.clearHistory()
            } else {
                for record in records {
                    switch record {
                    case let .favorite(value):
                        _ = try await repository.deleteLocalFavorite(gid: value.gid)
                    case let .bookmark(value):
                        _ = try await repository.deleteBookmark(gid: value.gid)
                    case .history:
                        break
                    }
                }
            }
            records = []
        } catch {
            self.error = Self.map(error)
            await reload()
        }
    }

    private func loadRecords() async throws -> [LocalGalleryRecord] {
        switch section {
        case .favorites:
            return try await repository.localFavorites().map(LocalGalleryRecord.favorite)
        case .bookmarks:
            return try await repository.bookmarks().map(LocalGalleryRecord.bookmark)
        case .history:
            return try await repository.history(limit: nil).map(LocalGalleryRecord.history)
        }
    }

    private static func map(_ error: any Error) -> AppError {
        if let error = error as? AppError { return error }
        if error is CancellationError { return .cancelled }
        return .database(.unavailable)
    }
}

public struct LocalGalleryRecordRow: View {
    private let record: LocalGalleryRecord
    private let onSelect: (() -> Void)?

    public init(record: LocalGalleryRecord, onSelect: (() -> Void)? = nil) {
        self.record = record
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GalleryCardView(
                gallery: record.gallery,
                layout: .list,
                showsReadProgress: record.section != .favorites,
                showsPageCount: true,
                onSelect: onSelect
            )

            HStack(spacing: 12) {
                Label(record.section.title, systemImage: record.section.systemImage)
                if let page = record.bookmarkPage {
                    Label("第 " + String(page + 1) + " 页", systemImage: "book.pages")
                }
                Text(record.date, style: .relative)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.leading, 94)
            .padding(.bottom, 5)
        }
    }
}

public struct LocalLibraryCollectionView: View {
    @StateObject private var viewModel: LocalLibraryViewModel

    private let section: LocalLibrarySection
    private let repository: any LibraryRepository
    private let onSelect: (Gallery) -> Void

    @State private var editorRecord: LocalGalleryRecord?
    @State private var isEditorPresented = false
    @State private var pendingDelete: LocalGalleryRecord?
    @State private var isClearConfirmationPresented = false

    public init(
        section: LocalLibrarySection,
        repository: any LibraryRepository,
        onSelect: @escaping (Gallery) -> Void = { _ in }
    ) {
        self.section = section
        self.repository = repository
        self.onSelect = onSelect
        _viewModel = StateObject(
            wrappedValue: LocalLibraryViewModel(section: section, repository: repository)
        )
    }

    public var body: some View {
        Group {
            if viewModel.isLoading && viewModel.records.isEmpty {
                ProgressView("正在读取" + section.title + "…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = viewModel.error, viewModel.records.isEmpty {
                ErrorPlaceholderView(error: error) {
                    Task { await viewModel.reload() }
                }
            } else if viewModel.filteredRecords.isEmpty {
                ContentUnavailableView {
                    Label(
                        viewModel.searchText.isEmpty ? "暂无" + section.title : "没有匹配的记录",
                        systemImage: section.systemImage
                    )
                } description: {
                    Text(
                        viewModel.searchText.isEmpty
                            ? emptyDescription
                            : "尝试更换关键词，或清除搜索条件。"
                    )
                } actions: {
                    if !viewModel.searchText.isEmpty {
                        Button("清除搜索") { viewModel.searchText = "" }
                    }
                }
            } else {
                List {
                    ForEach(viewModel.filteredRecords) { record in
                        LocalGalleryRecordRow(record: record) {
                            onSelect(record.gallery)
                        }
                        .contextMenu {
                            if section.supportsEditing {
                                Button("编辑", systemImage: "pencil") {
                                    editorRecord = record
                                    isEditorPresented = true
                                }
                            }
                            Button("删除", systemImage: "trash", role: .destructive) {
                                pendingDelete = record
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(section.title)
        .searchable(text: $viewModel.searchText, prompt: "搜索" + section.title)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if section.supportsEditing {
                    Button {
                        editorRecord = nil
                        isEditorPresented = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加" + section.title)
                }

                if !viewModel.records.isEmpty {
                    Menu {
                        Button("清空" + section.title, role: .destructive) {
                            isClearConfirmationPresented = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .task {
            await viewModel.loadIfNeeded()
        }
        .refreshable {
            await viewModel.reload()
        }
        .sheet(isPresented: $isEditorPresented) {
            LocalGalleryRecordEditorView(
                section: section,
                initialRecord: editorRecord,
                repository: repository
            ) {
                await viewModel.reload()
            }
        }
        .confirmationDialog(
            "确认删除这条记录？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )
        ) {
            Button("删除", role: .destructive) {
                guard let record = pendingDelete else { return }
                pendingDelete = nil
                Task { await viewModel.delete(record) }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "清空" + section.title + "？",
            isPresented: $isClearConfirmationPresented
        ) {
            Button("清空", role: .destructive) {
                Task { await viewModel.clear() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作不可撤销。")
        }
        .alert(
            "资料库操作失败",
            isPresented: Binding(
                get: { viewModel.error != nil && !viewModel.records.isEmpty },
                set: { if !$0 { viewModel.clearError() } }
            )
        ) {
            Button("确定") { viewModel.clearError() }
        } message: {
            Text(viewModel.error.map { localLibraryErrorMessage($0) } ?? "")
        }
    }

    private var emptyDescription: String {
        switch section {
        case .favorites:
            "本地收藏会保存在设备上，登录状态不会影响这里的内容。"
        case .bookmarks:
            "阅读过程中保存的页码书签会显示在这里。"
        case .history:
            "打开图库详情后，最近浏览记录会自动出现在这里。"
        }
    }
}

public struct LocalGalleryRecordEditorView: View {
    @Environment(\.dismiss) private var dismiss

    private let section: LocalLibrarySection
    private let initialRecord: LocalGalleryRecord?
    private let repository: any LibraryRepository
    private let onSaved: () async -> Void

    @State private var gidText: String
    @State private var title: String
    @State private var token: String
    @State private var pageText: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    public init(
        section: LocalLibrarySection,
        initialRecord: LocalGalleryRecord?,
        repository: any LibraryRepository,
        onSaved: @escaping () async -> Void
    ) {
        self.section = section
        self.initialRecord = initialRecord
        self.repository = repository
        self.onSaved = onSaved
        let gallery = initialRecord?.gallery
        _gidText = State(initialValue: gallery.map { String($0.gid) } ?? "")
        _title = State(initialValue: gallery?.title ?? "")
        _token = State(initialValue: gallery?.token ?? "")
        _pageText = State(initialValue: String((initialRecord?.bookmarkPage ?? 0) + 1))
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("图库信息") {
                    TextField("图库 ID", text: $gidText)
                        .disabled(initialRecord != nil)
                    TextField("标题", text: $title)
                    TextField("详情 Token（可选）", text: $token)
                }

                if section == .bookmarks {
                    Section("阅读位置") {
                        TextField("页码", text: $pageText)
                        Text("页码从 1 开始填写，保存时会转换为内部零基页码。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Text("手动添加适用于从其他来源导入的本地记录。打开详情需要同时填写有效的 Token。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(initialRecord == nil ? "添加" + section.title : "编辑" + section.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
            .alert("无法保存", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() async {
        guard !isSaving else { return }
        guard let gid = Int64(gidText.trimmingCharacters(in: .whitespacesAndNewlines)), gid > 0 else {
            errorMessage = "请输入有效的图库 ID。"
            return
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            errorMessage = "标题不能为空。"
            return
        }
        let page: Int
        if section == .bookmarks {
            guard let inputPage = Int(pageText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  inputPage > 0 else {
                errorMessage = "请输入大于 0 的页码。"
                return
            }
            page = inputPage - 1
        } else {
            page = 0
        }

        var gallery = initialRecord?.gallery ?? Gallery(gid: gid)
        gallery.gid = gid
        gallery.title = cleanTitle
        gallery.token = optionalText(token)
        isSaving = true
        defer { isSaving = false }

        do {
            switch section {
            case .favorites:
                try await repository.upsertLocalFavorite(
                    LocalFavoriteRecord(
                        gallery: gallery,
                        time: Int64(Date().timeIntervalSince1970 * 1_000)
                    )
                )
            case .bookmarks:
                try await repository.upsertBookmark(
                    BookmarkRecord(
                        gallery: gallery,
                        page: page,
                        time: Int64(Date().timeIntervalSince1970 * 1_000)
                    )
                )
            case .history:
                return
            }
            await onSaved()
            dismiss()
        } catch {
            errorMessage = localLibraryErrorMessage(error)
        }
    }
}

private func optionalText(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

func localLibraryErrorMessage(_ error: any Error) -> String {
    if let error = error as? AppError {
        return ErrorPresenter.presentation(for: error).message
    }
    if error is CancellationError {
        return "操作已取消。"
    }
    return "资料库操作失败，请稍后重试。"
}
