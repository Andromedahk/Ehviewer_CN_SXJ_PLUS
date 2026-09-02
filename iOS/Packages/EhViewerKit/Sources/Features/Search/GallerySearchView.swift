import Domain
import SwiftUI

@MainActor
public final class SearchViewModel: ObservableObject {
    @Published public var query: SearchQuery

    public init(query: SearchQuery = SearchQuery()) {
        self.query = query
    }

    public func removeTag(_ tag: String) {
        query.selectedTags.removeAll { $0 == tag }
    }

    public func applyTags(_ tags: Set<String>) {
        query.selectedTags = tags.sorted()
    }
}

/// The complete text-search form: keyword, scope, category, advanced filters, page range,
/// recent history, tag tokens, and saved/quick searches.
public struct GallerySearchView: View {
    @StateObject private var viewModel: SearchViewModel
    @StateObject private var historyStore: SearchHistoryStore
    @ObservedObject private var sessionStore: SearchSessionStore
    @FocusState private var isKeywordFocused: Bool

    @State private var showsCategoryPicker = false
    @State private var showsAdvancedSearch = false
    @State private var showsTagSelector = false
    @State private var showsSavedSearches = false
    @State private var showsImageSearch = false

    private let searchRepository: any SearchRulesRepository
    private let tagGroups: [GalleryTagGroup]
    private let onSearch: (SearchQuery) -> Void
    private let onImageSearch: (GalleryImageSearchRequest) -> Void
    private let onResume: () -> Void

    public init(
        initialQuery: SearchQuery = SearchQuery(),
        settings: any SettingsStore,
        searchRepository: any SearchRulesRepository,
        sessionStore: SearchSessionStore,
        tagGroups: [GalleryTagGroup] = SearchTagCatalog.defaultGroups,
        onSearch: @escaping (SearchQuery) -> Void = { _ in },
        onImageSearch: @escaping (GalleryImageSearchRequest) -> Void = { _ in },
        onResume: @escaping () -> Void = {}
    ) {
        _viewModel = StateObject(wrappedValue: SearchViewModel(query: initialQuery))
        _historyStore = StateObject(wrappedValue: SearchHistoryStore(settings: settings))
        _sessionStore = ObservedObject(wrappedValue: sessionStore)
        self.searchRepository = searchRepository
        self.tagGroups = tagGroups
        self.onSearch = onSearch
        self.onImageSearch = onImageSearch
        self.onResume = onResume
    }

    public var body: some View {
        Form {
            keywordSection
            suggestionSection
            resumeSection
            historySection
            scopeSection
            filtersSection
        }
        .navigationTitle("搜索")
        .toolbar {
            ToolbarItem {
                Button {
                    showsImageSearch = true
                } label: {
                    Image(systemName: "photo")
                }
                .accessibilityLabel("图片搜索")
            }
            ToolbarItem {
                Button {
                    showsSavedSearches = true
                } label: {
                    Image(systemName: "bookmark")
                }
                .accessibilityLabel("快速搜索")
            }
        }
        .sheet(isPresented: $showsCategoryPicker) {
            CategoryPicker(
                selection: viewModel.query.categories,
                onApply: { viewModel.query.categories = $0 }
            )
        }
        .sheet(isPresented: $showsAdvancedSearch) {
            AdvancedSearchView(
                selection: viewModel.query.advanced,
                onApply: { viewModel.query.advanced = $0 }
            )
        }
        .sheet(isPresented: $showsTagSelector) {
            TagSelectorView(
                groups: tagGroups,
                selection: Set(viewModel.query.selectedTags),
                onApply: { viewModel.applyTags($0) }
            )
        }
        .sheet(isPresented: $showsSavedSearches) {
            SavedSearchesView(
                repository: searchRepository,
                currentQuery: viewModel.query,
                onSelect: { query in
                    viewModel.query = query
                    showsSavedSearches = false
                    submit(query)
                }
            )
        }
        .sheet(isPresented: $showsImageSearch) {
            ImageSearchView(onSearch: onImageSearch)
        }
        .task {
            await historyStore.restore()
            await sessionStore.restore()
            if case let .text(query) = sessionStore.state?.origin {
                viewModel.query = query
            }
        }
    }

    private var keywordSection: some View {
        Section("关键词") {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(viewModel.query.scope.prompt, text: keywordBinding)
                    .focused($isKeywordFocused)
                    .onSubmit { submit() }
                if !viewModel.query.keyword.isEmpty {
                    Button {
                        viewModel.query.keyword = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除关键词")
                }
                Button {
                    submit()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.query.validationMessage != nil)
                .opacity(viewModel.query.validationMessage == nil ? 1 : 0.45)
                .accessibilityLabel("开始搜索")
                .accessibilityHint("使用当前关键词和筛选条件搜索图库")
            }

            if let validationMessage = viewModel.query.validationMessage {
                Text(validationMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var suggestionSection: some View {
        let suggestions = SearchSuggestionEngine.suggestions(
            for: viewModel.query.keyword,
            history: historyStore.entries,
            tagGroups: tagGroups
        )
        if isKeywordFocused, !suggestions.isEmpty {
            Section("搜索建议") {
                ForEach(suggestions) { suggestion in
                    Button {
                        viewModel.query.keyword = suggestion.replacement
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: suggestion.kind == .history ? "clock" : "tag")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.value)
                                    .foregroundStyle(.primary)
                                if let detail = suggestion.detail {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var resumeSection: some View {
        if let session = sessionStore.state, session.snapshot != nil {
            Section("继续搜索") {
                Button(action: onResume) {
                    Label(session.origin.title, systemImage: "arrow.uturn.forward.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private var historySection: some View {
        if !historyStore.entries.isEmpty {
            Section {
                ForEach(historyStore.entries, id: \.self) { entry in
                    HStack(spacing: 10) {
                        Button {
                            viewModel.query.keyword = entry
                        } label: {
                            Label(entry, systemImage: "clock.arrow.circlepath")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)

                        Button {
                            historyStore.remove(entry)
                        } label: {
                            Image(systemName: "xmark")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除搜索历史 " + entry)
                    }
                }
            } header: {
                HStack {
                    Text("搜索历史")
                    Spacer()
                    Button("清空") { historyStore.clear() }
                        .font(.caption)
                }
            }
        }
    }

    private var scopeSection: some View {
        Section("搜索范围") {
            Picker("范围", selection: scopeBinding) {
                ForEach(SearchScope.allCases, id: \.self) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .pickerStyle(.inline)

            Text(scopeDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var filtersSection: some View {
        Section("筛选条件") {
            Button {
                showsCategoryPicker = true
            } label: {
                filterRow(
                    title: "分类",
                    value: categorySummary,
                    systemImage: "square.grid.2x2"
                )
            }
            .buttonStyle(.plain)

            Button {
                showsAdvancedSearch = true
            } label: {
                filterRow(
                    title: "高级搜索",
                    value: advancedSummary,
                    systemImage: "slider.horizontal.3"
                )
            }
            .buttonStyle(.plain)

            Picker("最低评分", selection: minimumRatingBinding) {
                Text("不限").tag(0)
                ForEach(2...5, id: \.self) { rating in
                    Text(String(rating) + " 星及以上").tag(rating)
                }
            }

            pageRangeFields

            MultiTagFilter(
                tags: viewModel.query.selectedTags,
                onRemove: { viewModel.removeTag($0) },
                onChoose: { showsTagSelector = true }
            )
        }
    }

    private var pageRangeFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("页数范围", systemImage: "book.pages")
            HStack {
                TextField("起始页", text: pageFromBinding)
                    .textFieldStyle(.roundedBorder)
                Text("至")
                    .foregroundStyle(.secondary)
                TextField("结束页", text: pageToBinding)
                    .textFieldStyle(.roundedBorder)
                Text("页")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var keywordBinding: Binding<String> {
        Binding(
            get: { viewModel.query.keyword },
            set: { viewModel.query.keyword = $0 }
        )
    }

    private var scopeBinding: Binding<SearchScope> {
        Binding(
            get: { viewModel.query.scope },
            set: { viewModel.query.scope = $0 }
        )
    }

    private var minimumRatingBinding: Binding<Int> {
        Binding(
            get: { viewModel.query.minimumRating ?? 0 },
            set: { viewModel.query.minimumRating = $0 == 0 ? nil : $0 }
        )
    }

    private var pageFromBinding: Binding<String> {
        Binding(
            get: { viewModel.query.pageFrom.map(String.init) ?? "" },
            set: { viewModel.query.pageFrom = Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        )
    }

    private var pageToBinding: Binding<String> {
        Binding(
            get: { viewModel.query.pageTo.map(String.init) ?? "" },
            set: { viewModel.query.pageTo = Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        )
    }

    private var categorySummary: String {
        let count = viewModel.query.categories.count
        return count == GalleryCategory.allCases.count ? "全部分类" : "已选 " + String(count) + " 个"
    }

    private var advancedSummary: String {
        guard let advanced = viewModel.query.advanced else { return "未启用" }
        let count = advanced.rawValue.nonzeroBitCount
        return count == 0 ? "已启用（无额外选项）" : "已启用 " + String(count) + " 项"
    }

    private var scopeDescription: String {
        switch viewModel.query.scope {
        case .normal: "在公开图库中搜索标题、标签或其他内容。"
        case .subscriptions: "仅在已订阅的标签和上传者中搜索。"
        case .uploader: "把关键词作为上传者名称进行精确路径搜索。"
        case .tag: "把关键词作为标签名称进行路径搜索。"
        }
    }

    private func filterRow(title: String, value: String, systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func submit(_ query: SearchQuery? = nil) {
        let query = query ?? viewModel.query
        guard query.validationMessage == nil else { return }
        historyStore.record(query.effectiveKeyword)
        onSearch(query)
    }
}
