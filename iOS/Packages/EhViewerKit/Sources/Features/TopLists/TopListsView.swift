import Domain
import Foundation
import SwiftUI

public enum GalleryNavigationTarget: Hashable, Sendable {
    case gallery(gid: Int64, token: String)
    case reader(gallery: Gallery, initialPage: Int?)
    case list(GalleryListQuery)
    case search(SearchQuery)
    case imageSearch(GalleryImageSearchRequest)
    case resumeSearch
}

public enum TopListNavigationResolver {
    public static func destination(
        for item: TopListItem,
        type: TopListType
    ) -> GalleryNavigationTarget {
        if let url = URL(string: item.href) {
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 3,
               ["g", "mpv"].contains(parts[0].lowercased()),
               let gid = Int64(parts[1]), gid >= 0,
               isGalleryToken(parts[2]) {
                return .gallery(gid: gid, token: parts[2])
            }
            if parts.count >= 2, parts[0].caseInsensitiveCompare("uploader") == .orderedSame {
                return .list(GalleryListQuery(source: .uploader(parts[1].removingPercentEncoding ?? parts[1])))
            }
            if parts.count >= 2, parts[0].caseInsensitiveCompare("tag") == .orderedSame {
                return .list(GalleryListQuery(source: .tag(parts[1].removingPercentEncoding ?? parts[1])))
            }
        }
        if type == .uploader {
            return .list(GalleryListQuery(source: .uploader(item.value)))
        }
        return .list(GalleryListQuery(source: .search(item.value)))
    }

    private static func isGalleryToken(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
        }
    }
}

public enum TopListsState: Equatable, Sendable {
    case loading
    case content(TopListDetail)
    case failed(AppError)
}

@MainActor
public final class TopListsViewModel: ObservableObject {
    @Published public private(set) var state: TopListsState = .loading

    private let repository: any GalleryListRepository
    private var hasLoaded = false

    public init(repository: any GalleryListRepository) {
        self.repository = repository
    }

    public func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await load(forceRefresh: false)
    }

    public func refresh() async {
        await load(forceRefresh: true)
    }

    private func load(forceRefresh: Bool) async {
        if !hasLoaded { state = .loading }
        do {
            state = .content(try await repository.fetchTopLists(forceRefresh: forceRefresh))
            hasLoaded = true
        } catch let error as AppError {
            if error != .cancelled { state = .failed(error) }
            hasLoaded = true
        } catch {
            state = .failed(.remoteProtocolChanged)
            hasLoaded = true
        }
    }
}

public struct TopListsView: View {
    @StateObject private var viewModel: TopListsViewModel
    @State private var selectedType = TopListType.gallery

    private let onNavigate: (GalleryNavigationTarget) -> Void

    public init(
        repository: any GalleryListRepository,
        onNavigate: @escaping (GalleryNavigationTarget) -> Void = { _ in }
    ) {
        _viewModel = StateObject(wrappedValue: TopListsViewModel(repository: repository))
        self.onNavigate = onNavigate
    }

    public var body: some View {
        content
            .navigationTitle("排行榜")
            .toolbar {
                ToolbarItem {
                    Picker("排行榜类型", selection: $selectedType) {
                        ForEach(TopListType.allCases, id: \.self) { type in
                            Text(type.title).tag(type)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("排行榜类型：\(selectedType.title)")
                }
            }
            .task {
                await viewModel.loadIfNeeded()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.state {
        case .loading:
            ProgressView("正在加载排行榜…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(error):
            ErrorPlaceholderView(
                error: error,
                retry: { Task { await viewModel.refresh() } }
            )
        case let .content(detail):
            if let info = detail[selectedType] {
                rankingList(info)
            } else {
                ContentUnavailableView("暂无排行", systemImage: "chart.bar.xaxis")
            }
        }
    }

    private func rankingList(_ info: TopListInfo) -> some View {
        List {
            ForEach(TopListPeriod.allCases, id: \.self) { period in
                Section {
                    ForEach(Array(period.items(from: info).enumerated()), id: \.element.href) { index, item in
                        Button {
                            onNavigate(TopListNavigationResolver.destination(
                                for: item,
                                type: selectedType
                            ))
                        } label: {
                            HStack(spacing: 12) {
                                Text(String(index + 1))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(index < 3 ? Color.white : Color.secondary)
                                    .frame(width: 28, height: 28)
                                    .background(rankColor(index), in: Circle())
                                Text(item.value)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    periodHeader(period)
                }
            }
        }
        .listStyle(.automatic)
        .refreshable {
            await viewModel.refresh()
        }
    }

    @ViewBuilder
    private func periodHeader(_ period: TopListPeriod) -> some View {
        if selectedType == .gallery {
            Button {
                onNavigate(.list(GalleryListQuery(source: .topList(period.range))))
            } label: {
                HStack {
                    Text(period.title)
                    Spacer()
                    Label("查看完整列表", systemImage: "arrow.right.circle")
                        .font(.caption)
                        .textCase(nil)
                }
            }
            .buttonStyle(.plain)
        } else {
            Text(period.title)
        }
    }

    private func rankColor(_ index: Int) -> Color {
        switch index {
        case 0: .orange
        case 1: .gray
        case 2: .brown
        default: .secondary.opacity(0.12)
        }
    }
}

private enum TopListPeriod: CaseIterable, Hashable {
    case yesterday
    case pastMonth
    case pastYear
    case allTime

    var title: String {
        switch self {
        case .yesterday: "昨天"
        case .pastMonth: "过去一个月"
        case .pastYear: "过去一年"
        case .allTime: "有史以来"
        }
    }

    var range: GalleryTopListRange {
        switch self {
        case .yesterday: .yesterday
        case .pastMonth: .pastMonth
        case .pastYear: .pastYear
        case .allTime: .allTime
        }
    }

    func items(from info: TopListInfo) -> [TopListItem] {
        switch self {
        case .yesterday: info.yesterday
        case .pastMonth: info.pastMonth
        case .pastYear: info.pastYear
        case .allTime: info.allTime
        }
    }
}

private extension TopListType {
    var title: String {
        switch self {
        case .gallery: "画廊"
        case .uploader: "上传者"
        case .tagging: "标签"
        case .hentaiAtHome: "Hentai@Home"
        case .ehTracker: "EHTracker"
        case .cleanup: "整理"
        case .ratingAndReviewing: "评分与审核"
        }
    }
}
