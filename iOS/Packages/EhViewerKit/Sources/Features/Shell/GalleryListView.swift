import Domain
import SwiftUI

public enum GalleryDisplayMode: String, CaseIterable, Codable, Sendable {
    case list
    case grid

    public var title: String {
        switch self {
        case .list: "列表"
        case .grid: "网格"
        }
    }

    public var localizationKey: AppLocalizationKey {
        switch self {
        case .list: .displayList
        case .grid: .displayGrid
        }
    }

    public func localizedTitle(locale: Locale = .current) -> String {
        AppLocalization.string(localizationKey, locale: locale)
    }

    public var systemImage: String {
        switch self {
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        }
    }
}

public enum GalleryListState: Equatable, Sendable {
    case loading
    case content([Gallery])
    case empty
    case failed(AppError)
}

/// Shared list/grid container used by home, subscriptions, popular, favorites and history.
public struct GalleryListView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let state: GalleryListState
    private let displayMode: GalleryDisplayMode
    private let showsReadProgress: Bool
    private let showsPageCount: Bool
    private let emptyTitle: String
    private let emptyMessage: String
    private let canLoadMore: Bool
    private let isLoadingMore: Bool
    private let paginationRequestID: String?
    private let hasReachedPaginationEnd: Bool
    private let paginationError: AppError?
    private let allowsRefresh: Bool
    private let onRefresh: () async -> Void
    private let onLoadMore: () async -> Void
    private let onRetry: (() -> Void)?
    private let onSelect: (Gallery) -> Void

    public init(
        state: GalleryListState,
        displayMode: GalleryDisplayMode = .list,
        showsReadProgress: Bool = true,
        showsPageCount: Bool = true,
        emptyTitle: String = "暂无图库",
        emptyMessage: String = "下拉刷新，或换一个分类继续浏览。",
        canLoadMore: Bool = false,
        isLoadingMore: Bool = false,
        paginationRequestID: String? = nil,
        hasReachedPaginationEnd: Bool = false,
        paginationError: AppError? = nil,
        allowsRefresh: Bool = true,
        onRefresh: @escaping () async -> Void = {},
        onLoadMore: @escaping () async -> Void = {},
        onRetry: (() -> Void)? = nil,
        onSelect: @escaping (Gallery) -> Void = { _ in }
    ) {
        self.state = state
        self.displayMode = displayMode
        self.showsReadProgress = showsReadProgress
        self.showsPageCount = showsPageCount
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.canLoadMore = canLoadMore
        self.isLoadingMore = isLoadingMore
        self.paginationRequestID = paginationRequestID
        self.hasReachedPaginationEnd = hasReachedPaginationEnd
        self.paginationError = paginationError
        self.allowsRefresh = allowsRefresh
        self.onRefresh = onRefresh
        self.onLoadMore = onLoadMore
        self.onRetry = onRetry
        self.onSelect = onSelect
    }

    public var body: some View {
        if allowsRefresh {
            content
                .refreshable {
                    await onRefresh()
                }
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            ProgressView(AppLocalization.string(.actionLoading, locale: locale))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            ContentUnavailableView {
                Label {
                    Text(emptyTitle)
                } icon: {
                    Image(systemName: "books.vertical")
                }
            } description: {
                Text(emptyMessage.isEmpty
                    ? AppLocalization.string(.galleryRefreshHint, locale: locale)
                    : emptyMessage)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(error):
            ErrorPlaceholderView(error: error, retry: onRetry)
        case let .content(galleries):
            if galleries.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text(emptyTitle)
                    } icon: {
                        Image(systemName: "books.vertical")
                    }
                } description: {
                    Text(emptyMessage.isEmpty
                        ? AppLocalization.string(.galleryRefreshHint, locale: locale)
                        : emptyMessage)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                galleryContent(galleries)
            }
        }
    }

    @ViewBuilder
    private func galleryContent(_ galleries: [Gallery]) -> some View {
        switch displayMode {
        case .list:
            List {
                ForEach(galleries, id: \.gid) { gallery in
                    GalleryCardView(
                        gallery: gallery,
                        layout: .list,
                        showsReadProgress: showsReadProgress,
                        showsPageCount: showsPageCount,
                        onSelect: { onSelect(gallery) }
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
                paginationFooter
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
        case .grid:
            ScrollView {
                VStack(spacing: 12) {
                    LazyVGrid(
                        columns: [GridItem(
                            .adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 220 : 150),
                            spacing: 12
                        )],
                        spacing: 12
                    ) {
                        ForEach(galleries, id: \.gid) { gallery in
                            GalleryCardView(
                                gallery: gallery,
                                layout: .grid,
                                showsReadProgress: showsReadProgress,
                                showsPageCount: showsPageCount,
                                onSelect: { onSelect(gallery) }
                            )
                        }
                    }
                    paginationFooter
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder
    private var paginationFooter: some View {
        Group {
            if isLoadingMore {
                ProgressView(AppLocalization.string(.actionLoadingMore, locale: locale))
            } else if let paginationError {
                let presentation = ErrorPresenter.presentation(for: paginationError)
                VStack(spacing: 8) {
                    Text(presentation.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(AppLocalization.string(.actionRetry, locale: locale)) {
                        Task { await onLoadMore() }
                    }
                    .buttonStyle(.bordered)
                }
            } else if hasReachedPaginationEnd {
                Text("没有更多内容")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if canLoadMore {
                ProgressView()
                    .accessibilityLabel(AppLocalization.string(.actionLoadingMore, locale: locale))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .task(id: paginationRequestID) {
            guard paginationRequestID != nil,
                  canLoadMore,
                  paginationError == nil else { return }
            await onLoadMore()
        }
    }
}
