import Domain
import DownloadCore
import Foundation
import SwiftUI

public struct GalleryDetailView: View {
    @StateObject private var viewModel: GalleryDetailViewModel
    @State private var showsRatingEditor = false
    @State private var showsMetadata = false
    @State private var selectedRating = 5.0
    @State private var interactionSheet: GalleryInteractionSheet?
    private let translator: GalleryTagTranslator
    private let serverRepository: any GalleryServerInteractionRepository
    private let remoteFileDownloader: any RemoteFileDownloading
    private let onNavigate: (GalleryNavigationTarget) -> Void

    public init(
        gid: Int64,
        token: String,
        repository: any GalleryDetailRepository,
        serverRepository: any GalleryServerInteractionRepository,
        libraryRepository: any LibraryRepository,
        downloadRepository: any DownloadRepository,
        downloadController: any GalleryDownloadControlling,
        remoteFileDownloader: any RemoteFileDownloading,
        translator: GalleryTagTranslator = GalleryTagTranslator(),
        onNavigate: @escaping (GalleryNavigationTarget) -> Void = { _ in }
    ) {
        _viewModel = StateObject(wrappedValue: GalleryDetailViewModel(
            gid: gid,
            token: token,
            repository: repository,
            libraryRepository: libraryRepository,
            downloadRepository: downloadRepository,
            downloadController: downloadController
        ))
        self.translator = translator
        self.serverRepository = serverRepository
        self.remoteFileDownloader = remoteFileDownloader
        self.onNavigate = onNavigate
    }

    public var body: some View {
        Group {
            if let detail = viewModel.detail {
                detailContent(detail)
            } else if let error = viewModel.error {
                ErrorPlaceholderView(error: error) {
                    Task { await viewModel.refresh() }
                }
            } else {
                ProgressView("正在加载图库详情…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("图库详情")
        .toolbar {
            ToolbarItem {
                Menu {
                    Button {
                        interactionSheet = .favorites
                    } label: {
                        Label("远程收藏", systemImage: "star")
                    }
                    Button {
                        interactionSheet = .comments
                    } label: {
                        Label("评论", systemImage: "text.bubble")
                    }
                    Button {
                        interactionSheet = .myTags
                    } label: {
                        Label("My Tags", systemImage: "tag")
                    }
                    Divider()
                    Button {
                        interactionSheet = .torrents
                    } label: {
                        Label("Torrent", systemImage: "arrow.down.doc")
                    }
                    .disabled(viewModel.detail?.torrentUrl == nil)
                    Button {
                        interactionSheet = .archive
                    } label: {
                        Label("归档下载", systemImage: "archivebox")
                    }
                    .disabled(viewModel.detail?.archiveUrl == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("服务器操作")
                .disabled(viewModel.detail == nil)
            }
            ToolbarItem {
                if viewModel.isLoading, viewModel.detail != nil {
                    ProgressView()
                        .accessibilityLabel("正在刷新")
                } else {
                    Button {
                        Task { await viewModel.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("刷新详情")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = viewModel.refreshError {
                refreshErrorBanner(error)
            }
        }
        .task {
            await viewModel.loadIfNeeded()
        }
        .task {
            await viewModel.observeDownloads()
        }
        .alert("下载操作失败", isPresented: downloadErrorBinding) {
            Button("好", role: .cancel) { viewModel.dismissDownloadActionError() }
        } message: {
            Text(viewModel.downloadActionError.map {
                ErrorPresenter.presentation(for: $0).message
            } ?? "请稍后重试。")
        }
        .sheet(isPresented: $showsRatingEditor, onDismiss: {
            viewModel.dismissRatingError()
        }) {
            GalleryRatingEditor(
                rating: $selectedRating,
                isSubmitting: viewModel.isSubmittingRating,
                error: viewModel.ratingError,
                onSubmit: { rating in
                    await viewModel.submitRating(rating)
                }
            )
        }
        .sheet(item: $interactionSheet, onDismiss: {
            Task { await viewModel.refresh() }
        }) { sheet in
            interactionSheetContent(sheet)
        }
    }

    @ViewBuilder
    private func interactionSheetContent(_ sheet: GalleryInteractionSheet) -> some View {
        if let detail = viewModel.detail {
            switch sheet {
            case .favorites:
                RemoteFavoriteView(
                    gid: detail.gid,
                    token: detail.token ?? viewModel.tokenValue,
                    currentSlot: detail.favoriteSlot,
                    isFavorited: detail.isFavorited,
                    repository: serverRepository
                )
            case .comments:
                GalleryCommentsView(
                    gid: detail.gid,
                    token: detail.token ?? viewModel.tokenValue,
                    apiUID: detail.apiUid,
                    apiKey: detail.apiKey,
                    initial: detail.comments,
                    repository: serverRepository
                )
            case .myTags:
                MyTagsView(repository: serverRepository)
            case .torrents:
                TorrentListView(
                    gid: detail.gid,
                    token: detail.token ?? viewModel.tokenValue,
                    repository: serverRepository,
                    downloader: remoteFileDownloader
                )
            case .archive:
                ArchiveOptionsView(
                    gid: detail.gid,
                    token: detail.token ?? viewModel.tokenValue,
                    title: detail.title ?? "未命名图库",
                    repository: serverRepository,
                    downloader: remoteFileDownloader
                )
            }
        } else {
            ProgressView()
        }
    }

    private func detailContent(_ detail: GalleryDetail) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header(detail)
                ratingCard(detail)
                progressCards(detail)
                metadataCard(detail)

                if !detail.tags.isEmpty {
                    tagsCard(detail.tags)
                }
                if !detail.previewSet.isEmpty {
                    previewsCard(
                        detail.previewSet,
                        totalPages: detail.pageCount,
                        gallery: readerGallery(detail)
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: 880)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await viewModel.refresh()
        }
    }

    private func header(_ detail: GalleryDetail) -> some View {
        HStack(alignment: .top, spacing: 16) {
            GalleryRemoteImage(urlString: detail.thumb, systemImage: "books.vertical")
                .frame(width: 128, height: 184)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(.quaternary, lineWidth: 1)
                }

            VStack(alignment: .leading, spacing: 8) {
                Text(detail.title ?? "未命名图库")
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)

                if let japaneseTitle = detail.titleJpn,
                   japaneseTitle != detail.title {
                    Text(japaneseTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Text(categoryTitle(detail.category))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(categoryColor(detail.category).opacity(0.16), in: Capsule())
                    .foregroundStyle(categoryColor(detail.category))

                if let uploader = detail.uploader, !uploader.isEmpty {
                    Button {
                        onNavigate(.list(GalleryListQuery(source: .uploader(uploader))))
                    } label: {
                        Label(uploader, systemImage: "person")
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                }

                if let posted = detail.posted, !posted.isEmpty {
                    Label(posted, systemImage: "calendar")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("图库 #\(detail.gid)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func ratingCard(_ detail: GalleryDetail) -> some View {
        DetailCard(title: "评分", systemImage: "star.fill") {
            HStack(spacing: 14) {
                RatingStars(value: detail.rating)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(detail.rating.formatted(.number.precision(.fractionLength(2))))
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text("\(detail.ratingCount) 次评分")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if detail.rated {
                Label("你已评分", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if detail.apiUid >= 0, detail.apiKey?.isEmpty == false {
                Button(detail.rated ? "重新评分" : "给出评分") {
                    selectedRating = min(5, max(0.5, (detail.rating * 2).rounded() / 2))
                    showsRatingEditor = true
                }
                .buttonStyle(.bordered)
            } else {
                Label("登录后可以评分", systemImage: "person.crop.circle.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func progressCards(_ detail: GalleryDetail) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top),
                GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top)
            ],
            spacing: 12
        ) {
            DetailCard(title: "阅读进度", systemImage: "book.pages") {
                if let page = viewModel.currentPage {
                    Text("第 \(page) / \(max(detail.pageCount, page)) 页")
                        .font(.headline.monospacedDigit())
                    ProgressView(value: viewModel.readingProgress)
                    Text("上次阅读位置已从本地书签恢复")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("尚未开始阅读")
                        .font(.headline)
                    Text("共 \(detail.pageCount) 页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    onNavigate(.reader(
                        gallery: readerGallery(detail),
                        initialPage: viewModel.bookmark?.page
                    ))
                } label: {
                    Label(
                        viewModel.bookmark == nil ? "开始阅读" : "继续阅读",
                        systemImage: "book.pages"
                    )
                }
                .buttonStyle(.borderedProminent)
            }

            DetailCard(title: "下载状态", systemImage: downloadSystemImage) {
                Text(downloadStatusTitle)
                    .font(.headline)

                if let progress = viewModel.downloadProgress,
                   let download = viewModel.downloadInfo {
                    ProgressView(value: progress)
                    Text("已下载 \(download.downloaded) / \(download.total) 页")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if let download = viewModel.downloadInfo,
                          download.finished > 0 || download.total > 0 {
                    Text("已完成 \(download.finished) / \(download.total) 页")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("本地没有此图库的下载任务")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let download = viewModel.downloadInfo, let label = download.label, !label.isEmpty {
                    Label(label, systemImage: "tag")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                downloadActionButton(detail)
            }
        }
    }

    private func metadataCard(_ detail: GalleryDetail) -> some View {
        DetailCard(title: "元数据", systemImage: "info.circle") {
            DisclosureGroup(isExpanded: $showsMetadata) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 12) {
                    MetadataItem(title: "语言", value: detail.language ?? detail.simpleLanguage ?? "未知")
                    MetadataItem(title: "可见性", value: detail.visible ?? "未知")
                    MetadataItem(title: "文件大小", value: detail.size ?? "未知")
                    MetadataItem(title: "页数", value: "\(detail.pageCount)")
                    MetadataItem(title: "收藏人数", value: "\(detail.favoriteCount)")
                    MetadataItem(title: "种子", value: "\(detail.torrentCount)")
                    MetadataItem(title: "收藏状态", value: detail.isFavorited ? "已收藏" : "未收藏")
                    MetadataItem(title: "预览页", value: "\(detail.previewPages)")
                }

                if let parent = detail.parent, !parent.isEmpty {
                    Divider()
                    LabeledContent("父图库") {
                        Text(parent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    .font(.subheadline)
                }
            } label: {
                Text(showsMetadata ? "收起元数据" : "查看元数据")
                    .font(.subheadline.weight(.medium))
            }
        }
    }

    private func tagsCard(_ groups: [GalleryTagGroup]) -> some View {
        DetailCard(title: "标签与翻译", systemImage: "tag") {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 8) {
                    Text(translator.namespaceTitle(group.groupName))
                        .font(.subheadline.weight(.semibold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(group.tags, id: \.self) { tag in
                                tagButton(tag, namespace: group.groupName)
                            }
                        }
                    }
                }
            }
        }
    }

    private func tagButton(_ tag: String, namespace: String?) -> some View {
        let translated = translator.translation(namespace: namespace, tag: tag)
        let searchTag = tag.contains(":") || namespace == nil
            ? tag
            : (namespace ?? "") + ":" + tag
        return Button {
            onNavigate(.list(GalleryListQuery(source: .tag(searchTag))))
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(translated ?? tag)
                    .font(.caption.weight(.medium))
                if let translated, translated.caseInsensitiveCompare(tag) != .orderedSame {
                    Text(tag)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(translated.map { "\($0)，原标签 \(tag)" } ?? tag)
    }

    private func previewsCard(
        _ previews: [GalleryPreview],
        totalPages: Int,
        gallery: Gallery
    ) -> some View {
        DetailCard(title: "预览图", systemImage: "photo.on.rectangle.angled") {
            Text("显示 \(previews.count) 张预览，共 \(totalPages) 页")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(previews, id: \.position) { preview in
                        Button {
                            onNavigate(.reader(gallery: gallery, initialPage: preview.position))
                        } label: {
                            VStack(spacing: 5) {
                                GalleryPreviewImage(preview: preview)
                                .frame(width: 108, height: 148)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(.quaternary, lineWidth: 1)
                                }
                                Text("第 \(preview.position + 1) 页")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("打开阅读器并跳转到此页")
                    }
                }
            }
        }
    }

    private func readerGallery(_ detail: GalleryDetail) -> Gallery {
        var gallery = detail.gallery
        gallery.pages = detail.pageCount
        return gallery
    }

    private func refreshErrorBanner(_ error: AppError) -> some View {
        let presentation = ErrorPresenter.presentation(for: error)
        return HStack(spacing: 10) {
            Image(systemName: presentation.systemImage)
            Text("刷新失败，当前仍显示上次内容。")
                .font(.subheadline)
            Spacer(minLength: 8)
            Button("重试") {
                Task { await viewModel.refresh() }
            }
            Button {
                viewModel.dismissRefreshError()
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.thinMaterial)
    }

    private var downloadStatusTitle: String {
        if let phase = viewModel.downloadSnapshot?.phase {
            return switch phase {
            case .queued: "等待下载"
            case .downloading: "正在下载"
            case .committing: "正在写入 NAS"
            case .paused: "已暂停"
            case .finished: "下载完成"
            case .failed: "下载失败"
            }
        }
        guard let state = viewModel.downloadInfo?.state else { return "未下载" }
        return switch state {
        case .invalid, .none: "未下载"
        case .waiting: "等待下载"
        case .downloading: "正在下载"
        case .finished: "下载完成"
        case .failed: "下载失败"
        case .updating: "正在更新"
        case .goToNew: "发现新版本"
        case .unknown: "状态未知"
        }
    }

    private var downloadSystemImage: String {
        if let phase = viewModel.downloadSnapshot?.phase {
            return switch phase {
            case .queued: "clock"
            case .downloading: "arrow.down.circle.fill"
            case .committing: "externaldrive.connected.to.line.below"
            case .paused: "pause.circle.fill"
            case .finished: "checkmark.circle.fill"
            case .failed: "exclamationmark.circle.fill"
            }
        }
        guard let state = viewModel.downloadInfo?.state else { return "arrow.down.circle" }
        return switch state {
        case .waiting: "clock"
        case .downloading, .updating: "arrow.down.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .failed, .invalid: "exclamationmark.circle.fill"
        case .goToNew: "sparkles"
        case .none, .unknown: "arrow.down.circle"
        }
    }

    @ViewBuilder
    private func downloadActionButton(_ detail: GalleryDetail) -> some View {
        switch viewModel.downloadSnapshot?.phase {
        case .queued, .downloading, .committing:
            Button("暂停下载", systemImage: "pause.fill") {
                Task { await viewModel.pauseDownload() }
            }
            .buttonStyle(.bordered)
        case .paused:
            Button("继续下载", systemImage: "play.fill") {
                Task { await viewModel.resumeDownload() }
            }
            .buttonStyle(.borderedProminent)
        case .failed:
            Button("重试下载", systemImage: "arrow.clockwise") {
                Task { await viewModel.retryDownload() }
            }
            .buttonStyle(.borderedProminent)
        case .finished:
            Label("全部页面已保存", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case nil:
            Button("下载图库", systemImage: "arrow.down.circle") {
                Task { await viewModel.startDownload() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(detail.pageCount <= 0)
        }
    }

    private var downloadErrorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.downloadActionError != nil },
            set: { if !$0 { viewModel.dismissDownloadActionError() } }
        )
    }

    private func categoryTitle(_ category: Int) -> String {
        switch category {
        case GalleryCategory.doujinshi.rawValue: "同人志"
        case GalleryCategory.manga.rawValue: "漫画"
        case GalleryCategory.artistCG.rawValue: "画师 CG"
        case GalleryCategory.gameCG.rawValue: "游戏 CG"
        case GalleryCategory.imageSet.rawValue: "图集"
        case GalleryCategory.cosplay.rawValue: "Cosplay"
        case GalleryCategory.asianPorn.rawValue: "亚洲写真"
        case GalleryCategory.nonH.rawValue: "非 H"
        case GalleryCategory.western.rawValue: "西方"
        case GalleryCategory.misc.rawValue: "其他"
        default: "未知分类"
        }
    }

    private func categoryColor(_ category: Int) -> Color {
        switch category {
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

private struct DetailCard<Content: View>: View {
    let title: String
    let systemImage: String
    let content: Content

    init(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.secondary.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct MetadataItem: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.medium))
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GalleryRemoteImage: View {
    let urlString: String?
    let systemImage: String

    var body: some View {
        AsyncImage(url: urlString.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                image
                    .resizable()
                    .scaledToFill()
            case .empty:
                ZStack {
                    Color.secondary.opacity(0.08)
                    ProgressView()
                }
            case .failure:
                placeholder
            @unknown default:
                placeholder
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }
}

/// E-Hentai's legacy preview endpoint packs many thumbnails into one sprite image. The parsed
/// offsets are applied here so old and modern gallery pages share the same preview presentation.
private struct GalleryPreviewImage: View {
    let preview: GalleryPreview

    var body: some View {
        AsyncImage(url: preview.imageUrl.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                if hasCrop {
                    GeometryReader { geometry in
                        let scale = min(
                            geometry.size.width / CGFloat(preview.clipWidth),
                            geometry.size.height / CGFloat(preview.clipHeight)
                        )
                        image
                            .scaleEffect(scale, anchor: .topLeading)
                            .offset(
                                x: -CGFloat(preview.offsetX) * scale,
                                y: -CGFloat(preview.offsetY) * scale
                            )
                            .frame(
                                width: CGFloat(preview.clipWidth) * scale,
                                height: CGFloat(preview.clipHeight) * scale,
                                alignment: .topLeading
                            )
                            .clipped()
                            .position(
                                x: geometry.size.width / 2,
                                y: geometry.size.height / 2
                            )
                    }
                } else {
                    image
                        .resizable()
                        .scaledToFit()
                }
            case .empty:
                previewPlaceholder(showsProgress: true)
            case .failure:
                previewPlaceholder(showsProgress: false)
            @unknown default:
                previewPlaceholder(showsProgress: false)
            }
        }
        .background(Color.secondary.opacity(0.06))
    }

    private var hasCrop: Bool {
        preview.offsetX != GalleryPreview.unsetClipValue
            && preview.offsetY != GalleryPreview.unsetClipValue
            && preview.clipWidth > 0
            && preview.clipHeight > 0
    }

    private func previewPlaceholder(showsProgress: Bool) -> some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if showsProgress {
                ProgressView()
            } else {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct RatingStars: View {
    let value: Double

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { index in
                Image(systemName: symbol(for: index))
                    .foregroundStyle(.yellow)
            }
        }
        .font(.title3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("评分 \(value.formatted(.number.precision(.fractionLength(2))))，满分 5 分")
    }

    private func symbol(for index: Int) -> String {
        let difference = value - Double(index - 1)
        if difference >= 0.75 { return "star.fill" }
        if difference >= 0.25 { return "star.leadinghalf.filled" }
        return "star"
    }
}

private struct GalleryRatingEditor: View {
    @Binding var rating: Double
    let isSubmitting: Bool
    let error: AppError?
    let onSubmit: (Double) async -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                RatingStars(value: rating)
                    .font(.title)

                Text("\(rating.formatted(.number.precision(.fractionLength(1)))) / 5.0")
                    .font(.title2.weight(.bold).monospacedDigit())

                Slider(value: $rating, in: 0.5...5, step: 0.5) {
                    Text("评分")
                } minimumValueLabel: {
                    Text("0.5")
                } maximumValueLabel: {
                    Text("5.0")
                }

                if let error {
                    let presentation = ErrorPresenter.presentation(for: error)
                    Label(presentation.message, systemImage: presentation.systemImage)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer()
            }
            .padding(24)
            .navigationTitle("给图库评分")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("提交") {
                        Task {
                            if await onSubmit(rating) { dismiss() }
                        }
                    }
                    .disabled(isSubmitting)
                }
            }
            .overlay {
                if isSubmitting {
                    ProgressView("正在提交评分…")
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .interactiveDismissDisabled(isSubmitting)
        }
        .presentationDetents([.medium])
    }
}
