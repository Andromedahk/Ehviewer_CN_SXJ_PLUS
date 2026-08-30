import Domain
import DownloadCore
import Foundation
import SwiftUI

public enum GalleryInteractionSheet: String, Identifiable, Sendable {
    case favorites
    case comments
    case myTags
    case torrents
    case archive

    public var id: String { rawValue }
}

public struct RemoteFavoriteView: View {
    @StateObject private var model: RemoteFavoriteViewModel
    @Environment(\.dismiss) private var dismiss

    public init(
        gid: Int64,
        token: String,
        currentSlot: Int,
        isFavorited: Bool,
        repository: any GalleryServerInteractionRepository
    ) {
        _model = StateObject(wrappedValue: RemoteFavoriteViewModel(
            gid: gid,
            token: token,
            currentSlot: currentSlot,
            isFavorited: isFavorited,
            repository: repository
        ))
    }

    public var body: some View {
        NavigationStack {
            Form {
                if model.isLoading {
                    ProgressView("正在读取云端收藏分类…")
                } else {
                    Section("收藏分类") {
                        Picker("分类", selection: $model.selectedSlot) {
                            ForEach(model.categories, id: \.slot) { category in
                                Text("\(category.name)（\(category.count)）")
                                    .tag(category.slot)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                    Section("备注") {
                        TextField("可选，最多 250 个字符", text: $model.note, axis: .vertical)
                            .lineLimit(2...5)
                            .onChange(of: model.note) {
                                if model.note.count > 250 { model.note = String(model.note.prefix(250)) }
                            }
                    }
                    if model.isFavorited {
                        Section {
                            Button("从云端收藏中移除", role: .destructive) {
                                Task { if await model.remove() { dismiss() } }
                            }
                        }
                    }
                }
                if let error = model.error { InteractionErrorLabel(error: error) }
            }
            .navigationTitle("远程收藏")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { if await model.save() { dismiss() } }
                    }
                    .disabled(model.isLoading || model.isSubmitting || model.categories.isEmpty)
                }
            }
            .overlay {
                if model.isSubmitting {
                    ProgressView("正在同步收藏…")
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .task { await model.load() }
            .interactiveDismissDisabled(model.isSubmitting)
        }
    }
}

public struct GalleryCommentsView: View {
    @StateObject private var model: GalleryCommentsViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsEditor = false

    public init(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String?,
        initial: CommentList?,
        repository: any GalleryServerInteractionRepository
    ) {
        _model = StateObject(wrappedValue: GalleryCommentsViewModel(
            gid: gid,
            token: token,
            apiUID: apiUID,
            apiKey: apiKey,
            initial: initial,
            repository: repository
        ))
    }

    public var body: some View {
        NavigationStack {
            Group {
                if model.isLoading, model.comments.isEmpty {
                    ProgressView("正在加载评论…")
                } else if let error = model.error, model.comments.isEmpty {
                    ErrorPlaceholderView(error: error) { Task { await model.load() } }
                } else if model.comments.isEmpty {
                    ContentUnavailableView("暂无评论", systemImage: "text.bubble")
                } else {
                    List(model.comments, id: \.id) { comment in
                        CommentRow(
                            comment: comment,
                            canUseAPI: model.canUseAPI,
                            isVoting: model.votingCommentID == comment.id,
                            onVote: { vote in await model.vote(commentID: comment.id, vote: vote) },
                            onEdit: {
                                if await model.prepareEdit(commentID: comment.id) {
                                    showsEditor = true
                                }
                            }
                        )
                    }
                    .refreshable { await model.load() }
                }
            }
            .navigationTitle("评论")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        model.prepareNewComment()
                        showsEditor = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("发表评论")
                    .disabled(!model.canComment)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = model.actionError {
                    InteractionErrorLabel(error: error)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.bar)
                }
            }
            .task { await model.load() }
            .sheet(isPresented: $showsEditor) {
                CommentEditorView(model: model)
            }
        }
    }
}

public struct MyTagsView: View {
    @StateObject private var model: MyTagsViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsAddTag = false

    public init(repository: any GalleryServerInteractionRepository) {
        _model = StateObject(wrappedValue: MyTagsViewModel(repository: repository))
    }

    public var body: some View {
        NavigationStack {
            Group {
                if model.isLoading, model.tags.isEmpty {
                    ProgressView("正在加载 My Tags…")
                } else if let error = model.error, model.tags.isEmpty {
                    ErrorPlaceholderView(error: error) { Task { await model.load() } }
                } else if model.tags.isEmpty {
                    ContentUnavailableView("还没有自定义标签", systemImage: "tag")
                } else {
                    List {
                        ForEach(model.tags, id: \.userTagId) { tag in
                            HStack(spacing: 12) {
                                Image(systemName: tag.hidden ? "eye.slash.fill" : "eye.fill")
                                    .foregroundStyle(tag.hidden ? Color.orange : Color.accentColor)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tag.tagName ?? "未命名标签")
                                    Text(tag.watched ? "已订阅 · 权重 \(tag.tagWeight)" : "已隐藏 · 权重 \(tag.tagWeight)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("删除", role: .destructive) {
                                    Task { await model.delete(tag) }
                                }
                            }
                        }
                    }
                    .refreshable { await model.load() }
                }
            }
            .navigationTitle("My Tags")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsAddTag = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加标签")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = model.actionError {
                    InteractionErrorLabel(error: error)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.bar)
                }
            }
            .task { await model.load() }
            .sheet(isPresented: $showsAddTag) {
                AddMyTagView(model: model)
            }
        }
    }
}

public struct TorrentListView: View {
    @StateObject private var model: TorrentListViewModel
    @Environment(\.dismiss) private var dismiss

    public init(
        gid: Int64,
        token: String,
        repository: any GalleryServerInteractionRepository,
        downloader: any RemoteFileDownloading
    ) {
        _model = StateObject(wrappedValue: TorrentListViewModel(
            gid: gid,
            token: token,
            repository: repository,
            downloader: downloader
        ))
    }

    public var body: some View {
        NavigationStack {
            Group {
                if model.isLoading, model.torrents.isEmpty {
                    ProgressView("正在读取 Torrent 列表…")
                } else if let error = model.error, model.torrents.isEmpty {
                    ErrorPlaceholderView(error: error) { Task { await model.load() } }
                } else if model.torrents.isEmpty {
                    ContentUnavailableView("没有可用 Torrent", systemImage: "arrow.down.doc")
                } else {
                    List(model.torrents, id: \.url) { torrent in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(torrent.name)
                                .font(.headline)
                                .textSelection(.enabled)
                            Text(torrent.posted)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack {
                                Button("下载 .torrent") {
                                    Task { await model.download(torrent) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.downloadingURL != nil)
                                if model.downloadingURL == torrent.url { ProgressView() }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Torrent")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                downloadFooter(files: model.downloadedFiles, error: model.actionError)
            }
            .task { await model.load() }
        }
    }
}

public struct ArchiveOptionsView: View {
    @StateObject private var model: ArchiveOptionsViewModel
    @Environment(\.dismiss) private var dismiss

    public init(
        gid: Int64,
        token: String,
        title: String,
        repository: any GalleryServerInteractionRepository,
        downloader: any RemoteFileDownloading
    ) {
        _model = StateObject(wrappedValue: ArchiveOptionsViewModel(
            gid: gid,
            token: token,
            title: title,
            repository: repository,
            downloader: downloader
        ))
    }

    public var body: some View {
        NavigationStack {
            Group {
                if model.isLoading, model.archiver == nil, model.options == nil {
                    ProgressView("正在读取归档选项…")
                } else if let error = model.error, model.archiver == nil, model.options == nil {
                    ErrorPlaceholderView(error: error) { Task { await model.load() } }
                } else {
                    List {
                        if let archiver = model.archiver {
                            Section("站点 Archiver") {
                                if let funds = archiver.funds { LabeledContent("可用额度", value: funds) }
                                archiveDownloadRow(
                                    title: "原始归档",
                                    cost: archiver.originalCost,
                                    size: archiver.originalSize,
                                    actionURL: archiver.originalURL,
                                    type: .original
                                )
                                archiveDownloadRow(
                                    title: "重采样归档",
                                    cost: archiver.resampleCost,
                                    size: archiver.resampleSize,
                                    actionURL: archiver.resampleURL,
                                    type: .resample
                                )
                            }
                        }
                        if let options = model.options, !options.options.isEmpty {
                            Section("Hentai@Home 下载") {
                                ForEach(options.options, id: \.resolution) { option in
                                    Button {
                                        Task { await model.requestHAtH(option) }
                                    } label: {
                                        HStack {
                                            Text(option.name)
                                            Spacer()
                                            if model.requestingResolution == option.resolution { ProgressView() }
                                        }
                                    }
                                    .disabled(model.isBusy)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("归档下载")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    if let message = model.successMessage {
                        Label(message, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    downloadFooter(files: model.downloadedFiles, error: model.actionError)
                }
            }
            .task { await model.load() }
        }
    }

    private func archiveDownloadRow(
        title: String,
        cost: String?,
        size: String?,
        actionURL: String?,
        type: ArchiverDownloadType
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            Text([cost, size].compactMap { $0 }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("获取并下载") {
                guard let actionURL else { return }
                Task { await model.download(actionURL: actionURL, type: type) }
            }
            .buttonStyle(.bordered)
            .disabled(actionURL == nil || model.isBusy)
            if model.downloadingType == type { ProgressView("正在下载…") }
        }
        .padding(.vertical, 3)
    }
}

@MainActor
private final class RemoteFavoriteViewModel: ObservableObject {
    @Published var categories: [FavoriteCategorySummary] = []
    @Published var selectedSlot: Int
    @Published var note = ""
    @Published var isLoading = false
    @Published var isSubmitting = false
    @Published var error: AppError?
    let isFavorited: Bool
    private let gid: Int64
    private let token: String
    private let repository: any GalleryServerInteractionRepository
    private var loaded = false

    init(gid: Int64, token: String, currentSlot: Int, isFavorited: Bool, repository: any GalleryServerInteractionRepository) {
        self.gid = gid
        self.token = token
        self.selectedSlot = (0...9).contains(currentSlot) ? currentSlot : 0
        self.isFavorited = isFavorited
        self.repository = repository
    }

    func load() async {
        guard !loaded else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            categories = try await repository.fetchFavoriteCategories(forceRefresh: false)
            if !categories.contains(where: { $0.slot == selectedSlot }) {
                selectedSlot = categories.first?.slot ?? 0
            }
            loaded = true
        } catch { self.error = mapInteractionError(error) }
    }

    func save() async -> Bool { await submit(category: selectedSlot) }
    func remove() async -> Bool { await submit(category: nil) }

    private func submit(category: Int?) async -> Bool {
        guard !isSubmitting else { return false }
        isSubmitting = true
        error = nil
        defer { isSubmitting = false }
        do {
            try await repository.setFavorite(gid: gid, token: token, category: category, note: note)
            return true
        } catch {
            self.error = mapInteractionError(error)
            return false
        }
    }
}

@MainActor
private final class GalleryCommentsViewModel: ObservableObject {
    @Published var comments: [Comment]
    @Published var isLoading = false
    @Published var isSubmitting = false
    @Published var error: AppError?
    @Published var actionError: AppError?
    @Published var votingCommentID: Int64?
    @Published var editingCommentID: Int64?
    @Published var draft = ""
    private let gid: Int64
    private let token: String
    private let apiUID: Int64
    private let apiKey: String?
    private let repository: any GalleryServerInteractionRepository
    private var loaded = false

    init(gid: Int64, token: String, apiUID: Int64, apiKey: String?, initial: CommentList?, repository: any GalleryServerInteractionRepository) {
        self.gid = gid
        self.token = token
        self.apiUID = apiUID
        self.apiKey = apiKey
        self.comments = initial?.comments ?? []
        self.repository = repository
    }

    var canUseAPI: Bool { apiUID >= 0 && apiKey?.isEmpty == false }
    var canComment: Bool { canUseAPI }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            comments = try await repository.fetchComments(
                gid: gid,
                token: token,
                allComments: true,
                forceRefresh: loaded
            ).comments
            error = nil
            loaded = true
        } catch { self.error = mapInteractionError(error) }
    }

    func prepareNewComment() {
        editingCommentID = nil
        draft = ""
        actionError = nil
    }

    func prepareEdit(commentID: Int64) async -> Bool {
        guard let apiKey, canUseAPI else { actionError = .authentication(.required); return false }
        actionError = nil
        do {
            let editable = try await repository.fetchEditableComment(
                gid: gid,
                token: token,
                apiUID: apiUID,
                apiKey: apiKey,
                commentID: commentID
            )
            editingCommentID = editable.id
            draft = editable.comment
            return true
        } catch {
            actionError = mapInteractionError(error)
            return false
        }
    }

    func submit() async -> Bool {
        guard !isSubmitting, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        isSubmitting = true
        actionError = nil
        defer { isSubmitting = false }
        do {
            let result = try await repository.submitComment(
                gid: gid,
                token: token,
                comment: draft,
                commentID: editingCommentID
            )
            comments = result.comments
            draft = ""
            editingCommentID = nil
            return true
        } catch {
            actionError = mapInteractionError(error)
            return false
        }
    }

    func vote(commentID: Int64, vote: Int) async {
        guard votingCommentID == nil, let apiKey, canUseAPI else { return }
        votingCommentID = commentID
        actionError = nil
        defer { votingCommentID = nil }
        do {
            let result = try await repository.voteComment(
                gid: gid,
                token: token,
                apiUID: apiUID,
                apiKey: apiKey,
                commentID: commentID,
                vote: vote
            )
            guard let index = comments.firstIndex(where: { $0.id == result.id }) else { return }
            comments[index].score = result.score
            comments[index].voteUpEd = result.vote > 0
            comments[index].voteDownEd = result.vote < 0
        } catch { actionError = mapInteractionError(error) }
    }
}

@MainActor
private final class MyTagsViewModel: ObservableObject {
    @Published var tags: [UserTag] = []
    @Published var isLoading = false
    @Published var isSubmitting = false
    @Published var error: AppError?
    @Published var actionError: AppError?
    private let repository: any GalleryServerInteractionRepository

    init(repository: any GalleryServerInteractionRepository) { self.repository = repository }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            tags = try await repository.fetchMyTags(forceRefresh: !tags.isEmpty).userTags
            error = nil
        } catch { self.error = mapInteractionError(error) }
    }

    func add(name: String, watched: Bool, color: String, weight: Int) async -> Bool {
        guard !isSubmitting else { return false }
        isSubmitting = true
        actionError = nil
        defer { isSubmitting = false }
        do {
            tags = try await repository.addMyTag(
                name: name,
                watched: watched,
                hidden: !watched,
                color: color.isEmpty ? nil : color,
                weight: weight
            ).userTags
            return true
        } catch {
            actionError = mapInteractionError(error)
            return false
        }
    }

    func delete(_ tag: UserTag) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        actionError = nil
        defer { isSubmitting = false }
        do { tags = try await repository.deleteMyTag(tag).userTags }
        catch { actionError = mapInteractionError(error) }
    }
}

@MainActor
private final class TorrentListViewModel: ObservableObject {
    @Published var torrents: [TorrentInfo] = []
    @Published var downloadedFiles: [RemoteFileDownloadResult] = []
    @Published var isLoading = false
    @Published var error: AppError?
    @Published var actionError: AppError?
    @Published var downloadingURL: String?
    private let gid: Int64
    private let token: String
    private let repository: any GalleryServerInteractionRepository
    private let downloader: any RemoteFileDownloading

    init(gid: Int64, token: String, repository: any GalleryServerInteractionRepository, downloader: any RemoteFileDownloading) {
        self.gid = gid
        self.token = token
        self.repository = repository
        self.downloader = downloader
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do { torrents = try await repository.fetchTorrents(gid: gid, token: token, forceRefresh: !torrents.isEmpty) }
        catch { self.error = mapInteractionError(error) }
    }

    func download(_ torrent: TorrentInfo) async {
        guard downloadingURL == nil, let url = URL(string: torrent.url) else { return }
        downloadingURL = torrent.url
        actionError = nil
        defer { downloadingURL = nil }
        do {
            let result = try await downloader.download(RemoteFileDownloadRequest(
                sourceURL: url,
                suggestedFileName: torrent.name + (torrent.name.hasSuffix(".torrent") ? "" : ".torrent")
            ))
            downloadedFiles.append(result)
        } catch { actionError = mapInteractionError(error) }
    }
}

@MainActor
private final class ArchiveOptionsViewModel: ObservableObject {
    @Published var options: ArchiveResult?
    @Published var archiver: ArchiverData?
    @Published var downloadedFiles: [RemoteFileDownloadResult] = []
    @Published var isLoading = false
    @Published var error: AppError?
    @Published var actionError: AppError?
    @Published var successMessage: String?
    @Published var requestingResolution: String?
    @Published var downloadingType: ArchiverDownloadType?
    private let gid: Int64
    private let token: String
    private let title: String
    private let repository: any GalleryServerInteractionRepository
    private let downloader: any RemoteFileDownloading

    init(gid: Int64, token: String, title: String, repository: any GalleryServerInteractionRepository, downloader: any RemoteFileDownloading) {
        self.gid = gid
        self.token = token
        self.title = title
        self.repository = repository
        self.downloader = downloader
    }

    var isBusy: Bool { requestingResolution != nil || downloadingType != nil }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        async let loadedOptions = try? repository.fetchArchiveOptions(gid: gid, token: token, forceRefresh: false)
        async let loadedArchiver = try? repository.fetchArchiver(gid: gid, token: token, forceRefresh: false)
        options = await loadedOptions
        archiver = await loadedArchiver
        if options == nil, archiver == nil { error = .network(.badResponse) }
    }

    func requestHAtH(_ option: ArchiveOption) async {
        guard !isBusy, let parameterOr = options?.parameterOr, !parameterOr.isEmpty else { return }
        requestingResolution = option.resolution
        actionError = nil
        successMessage = nil
        defer { requestingResolution = nil }
        do {
            try await repository.requestHAtHArchive(
                gid: gid,
                token: token,
                parameterOr: parameterOr,
                resolution: option.resolution
            )
            successMessage = "H@H 下载请求已提交"
        } catch { actionError = mapInteractionError(error) }
    }

    func download(actionURL: String, type: ArchiverDownloadType) async {
        guard !isBusy else { return }
        downloadingType = type
        actionError = nil
        successMessage = nil
        defer { downloadingType = nil }
        do {
            let remote = try await repository.prepareArchiverDownload(
                gid: gid,
                token: token,
                actionURL: actionURL,
                type: type
            )
            guard let url = URL(string: remote) else { throw AppError.remoteProtocolChanged }
            let file = try await downloader.download(RemoteFileDownloadRequest(
                sourceURL: url,
                suggestedFileName: "[\(gid)] \(title).zip"
            ))
            downloadedFiles.append(file)
            successMessage = "归档已保存到 EhViewer Downloads"
        } catch { actionError = mapInteractionError(error) }
    }
}

private struct CommentRow: View {
    let comment: Comment
    let canUseAPI: Bool
    let isVoting: Bool
    let onVote: (Int) async -> Void
    let onEdit: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(comment.user ?? "匿名用户").font(.headline)
                Spacer()
                Text("得分 \(comment.score)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(safeCommentText(comment.comment ?? ""))
                .textSelection(.enabled)
            HStack(spacing: 12) {
                if comment.voteUpAble {
                    Button { Task { await onVote(1) } } label: {
                        Label("赞", systemImage: comment.voteUpEd ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                    .disabled(!canUseAPI || isVoting)
                }
                if comment.voteDownAble {
                    Button { Task { await onVote(-1) } } label: {
                        Label("踩", systemImage: comment.voteDownEd ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    }
                    .disabled(!canUseAPI || isVoting)
                }
                if comment.editable {
                    Button("编辑") { Task { await onEdit() } }
                        .disabled(!canUseAPI)
                }
                if isVoting { ProgressView() }
            }
            .buttonStyle(.borderless)
            if let voteState = comment.voteState, !voteState.isEmpty {
                DisclosureGroup("投票状态") {
                    Text(voteState).font(.caption).textSelection(.enabled)
                }
            }
        }
        .padding(.vertical, 5)
    }
}

private struct CommentEditorView: View {
    @ObservedObject var model: GalleryCommentsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $model.draft)
                    .frame(minHeight: 220)
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                if let error = model.actionError { InteractionErrorLabel(error: error) }
                Spacer()
            }
            .padding(16)
            .navigationTitle(model.editingCommentID == nil ? "发表评论" : "编辑评论")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("提交") {
                        Task { if await model.submit() { dismiss() } }
                    }
                    .disabled(model.isSubmitting || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .overlay {
                if model.isSubmitting {
                    ProgressView("正在提交评论…")
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .interactiveDismissDisabled(model.isSubmitting)
        }
    }
}

private struct AddMyTagView: View {
    @ObservedObject var model: MyTagsViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var watched = true
    @State private var color = ""
    @State private var weight = 10

    var body: some View {
        NavigationStack {
            Form {
                TextField("例如 female:teacher", text: $name)
                    .autocorrectionDisabled()
                Picker("用途", selection: $watched) {
                    Text("订阅").tag(true)
                    Text("隐藏").tag(false)
                }
                TextField("颜色（可选，如 #3377FF）", text: $color)
                Stepper("权重：\(weight)", value: $weight, in: -100...100)
                if let error = model.actionError { InteractionErrorLabel(error: error) }
            }
            .navigationTitle("添加 My Tag")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        Task {
                            if await model.add(name: name, watched: watched, color: color, weight: weight) {
                                dismiss()
                            }
                        }
                    }
                    .disabled(model.isSubmitting || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .interactiveDismissDisabled(model.isSubmitting)
        }
    }
}

private struct InteractionErrorLabel: View {
    let error: AppError
    var body: some View {
        let presentation = ErrorPresenter.presentation(for: error)
        Label(presentation.message, systemImage: presentation.systemImage)
            .font(.subheadline)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@ViewBuilder
private func downloadFooter(files: [RemoteFileDownloadResult], error: AppError?) -> some View {
    if !files.isEmpty || error != nil {
        VStack(alignment: .leading, spacing: 7) {
            if let error { InteractionErrorLabel(error: error) }
            ForEach(files, id: \.fileURL) { file in
                HStack {
                    Label(file.fileURL.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                    ShareLink(item: file.fileURL) {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                    .font(.caption)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.bar)
    }
}

private func mapInteractionError(_ error: any Error) -> AppError {
    if let error = error as? AppError { return error }
    if error is CancellationError { return .cancelled }
    return .network(.badResponse)
}

private func safeCommentText(_ value: String) -> String {
    var result = value
        .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        .replacingOccurrences(of: #"(?i)</p\s*>"#, with: "\n", options: .regularExpression)
        .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    let entities = [
        "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
        "&#39;": "'", "&nbsp;": " "
    ]
    for (entity, replacement) in entities {
        result = result.replacingOccurrences(of: entity, with: replacement)
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
}
