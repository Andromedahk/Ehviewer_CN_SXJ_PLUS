import Domain
import SwiftUI

public struct GalleryBrowserView: View {
    @StateObject private var viewModel: GalleryListViewModel
    @AppStorage("gallery.display-mode") private var displayModeValue = GalleryDisplayMode.list.rawValue
    @AppStorage("show_read_progress") private var showsReadProgress = true
    @AppStorage("show_gallery_pages") private var showsGalleryPages = true
    @State private var showsCategoryFilter = false
    @State private var showsJump = false

    private let onSelect: (Gallery) -> Void
    private let onSnapshot: (GalleryListSnapshot) -> Void

    public init(
        query: GalleryListQuery,
        repository: any GalleryListRepository,
        restoredSnapshot: GalleryListSnapshot? = nil,
        imageSearchRequest: GalleryImageSearchRequest? = nil,
        onSnapshot: @escaping (GalleryListSnapshot) -> Void = { _ in },
        onSelect: @escaping (Gallery) -> Void = { _ in }
    ) {
        _viewModel = StateObject(wrappedValue: GalleryListViewModel(
            query: query,
            repository: repository,
            restoredSnapshot: restoredSnapshot,
            imageSearchRequest: imageSearchRequest
        ))
        self.onSnapshot = onSnapshot
        self.onSelect = onSelect
    }

    public var body: some View {
        GalleryListView(
            state: viewModel.state,
            displayMode: displayMode,
            showsReadProgress: showsReadProgress,
            showsPageCount: showsGalleryPages,
            emptyTitle: emptyTitle,
            emptyMessage: emptyMessage,
            canLoadMore: viewModel.canLoadMore,
            isLoadingMore: viewModel.isLoadingMore,
            paginationRequestID: viewModel.paginationRequestID,
            hasReachedPaginationEnd: viewModel.hasReachedPaginationEnd,
            paginationError: viewModel.paginationError,
            allowsRefresh: viewModel.allowsRefresh,
            onRefresh: { await viewModel.refresh() },
            onLoadMore: { await viewModel.loadNext() },
            onRetry: { Task { await viewModel.retry() } },
            onSelect: onSelect
        )
        .navigationTitle(viewModel.query.source.title)
        .safeAreaInset(edge: .top, spacing: 0) {
            statusBar
        }
        .toolbar {
            if viewModel.query.source.supportsCategoryFilter {
                ToolbarItem {
                    Button {
                        showsCategoryFilter = true
                    } label: {
                        Image(systemName: isFiltering
                            ? "line.3.horizontal.decrease.circle.fill"
                            : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("分类筛选")
                }
            }

            if viewModel.paginationStyle != .none {
                ToolbarItem {
                    Button {
                        showsJump = true
                    } label: {
                        Image(systemName: "calendar.badge.clock")
                    }
                    .accessibilityLabel("页码或日期跳转")
                }
            }

            ToolbarItem {
                Menu {
                    Picker("显示方式", selection: displayModeBinding) {
                        ForEach(GalleryDisplayMode.allCases, id: \.self) { mode in
                            Label(mode.title, systemImage: mode.systemImage)
                                .tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: displayMode.systemImage)
                }
                .accessibilityLabel("显示方式：\(displayMode.title)")
            }
        }
        .sheet(isPresented: $showsCategoryFilter) {
            GalleryCategoryPicker(
                selection: viewModel.query.selectedCategories,
                onApply: { categories in
                    Task { await viewModel.applyCategories(categories) }
                }
            )
        }
        .sheet(isPresented: $showsJump) {
            GalleryJumpView(
                style: viewModel.paginationStyle,
                onPage: { page in Task { await viewModel.jump(toPage: page) } },
                onDate: { target in Task { await viewModel.jump(to: target) } }
            )
        }
        .task {
            await viewModel.loadIfNeeded()
        }
        .onChange(of: viewModel.snapshot) { _, snapshot in
            onSnapshot(snapshot)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Text(viewModel.query.source.subtitle)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let summary = paginationSummary {
                Text(summary)
                    .monospacedDigit()
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var paginationSummary: String? {
        switch viewModel.paginationStyle {
        case .none:
            return viewModel.galleries.isEmpty ? nil : "\(viewModel.galleries.count) 项"
        case let .numbered(current, total):
            return "第 \(current)/\(total) 页"
        case let .cursor(resultCount):
            if let resultCount { return "约 \(resultCount) 项" }
            return "已载入 \(viewModel.galleries.count) 项"
        }
    }

    private var emptyTitle: String {
        viewModel.hasNoWatchedTags ? "还没有订阅标签" : "暂无图库"
    }

    private var emptyMessage: String {
        viewModel.hasNoWatchedTags
            ? "请先在 My Tags 中添加关注标签，再回来刷新。"
            : "下拉刷新，或换一个分类继续浏览。"
    }

    private var isFiltering: Bool {
        viewModel.query.includedCategoryMask != GalleryCategory.allMask
    }

    private var displayMode: GalleryDisplayMode {
        GalleryDisplayMode(rawValue: displayModeValue) ?? .list
    }

    private var displayModeBinding: Binding<GalleryDisplayMode> {
        Binding(
            get: { displayMode },
            set: { displayModeValue = $0.rawValue }
        )
    }
}

private extension GalleryListSource {
    var title: String {
        switch self {
        case .home: "首页"
        case .subscriptions: "订阅"
        case .popular: "热门"
        case let .topList(range): range.title
        case let .uploader(name): "上传者：\(name)"
        case let .tag(tag): "标签：\(tag)"
        case let .search(keyword): "搜索：\(keyword)"
        case .imageSearch: "图片搜索"
        }
    }

    var subtitle: String {
        switch self {
        case .home: "最新上传的图库"
        case .subscriptions: "你关注的标签和上传者"
        case .popular: "当前热门图库"
        case .topList: "排行榜图库"
        case .uploader: "该上传者发布的图库"
        case .tag: "包含该标签的图库"
        case .search: "关键词搜索结果"
        case .imageSearch: "相似图片搜索结果"
        }
    }
}

private extension GalleryTopListRange {
    var title: String {
        switch self {
        case .allTime: "有史以来排行"
        case .pastYear: "过去一年排行"
        case .pastMonth: "过去一个月排行"
        case .yesterday: "昨日排行"
        }
    }
}
