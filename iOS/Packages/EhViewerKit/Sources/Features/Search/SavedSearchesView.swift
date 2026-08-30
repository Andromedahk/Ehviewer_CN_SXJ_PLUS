import Domain
import SwiftUI

@MainActor
public final class SavedSearchesViewModel: ObservableObject {
    @Published public private(set) var searches: [SavedSearchRecord] = []
    @Published public private(set) var isLoading = false
    @Published public var errorMessage: String?

    private let repository: any SearchRulesRepository

    public init(repository: any SearchRulesRepository) {
        self.repository = repository
    }

    public func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            searches = try await repository.savedSearches()
            errorMessage = nil
        } catch {
            errorMessage = "无法读取快速搜索，请稍后重试。"
        }
    }

    public func save(_ search: SavedSearchRecord) async -> Bool {
        do {
            _ = try await repository.upsertSavedSearch(search)
            await load()
            return true
        } catch let error as AppError where error == .database(.constraintViolation) {
            errorMessage = "快速搜索名称已存在，或名称不能为空。"
            return false
        } catch {
            errorMessage = "保存快速搜索失败，请稍后重试。"
            return false
        }
    }

    public func delete(at offsets: IndexSet) async {
        let ids = offsets.compactMap { index in
            searches.indices.contains(index) ? searches[index].id : nil
        }
        for id in ids {
            do {
                _ = try await repository.deleteSavedSearch(id: id)
            } catch {
                errorMessage = "删除快速搜索失败，请稍后重试。"
            }
        }
        await load()
    }

    public func move(from source: IndexSet, to destination: Int) async {
        guard let first = source.first, source.count == 1 else { return }
        let adjustedDestination = destination > first ? destination - 1 : destination
        guard first != adjustedDestination,
              searches.indices.contains(first),
              adjustedDestination >= 0,
              adjustedDestination < searches.count else { return }
        do {
            try await repository.moveSavedSearch(from: first, to: adjustedDestination)
            await load()
        } catch {
            errorMessage = "调整快速搜索顺序失败，请稍后重试。"
        }
    }
}

/// Quick-search drawer/sheet. It can execute an existing query or save the current form state.
public struct SavedSearchesView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: SavedSearchesViewModel
    @State private var showsNamePrompt = false
    @State private var name = ""

    private let repository: any SearchRulesRepository
    private let currentQuery: SearchQuery?
    private let onSelect: (SearchQuery) -> Void

    public init(
        repository: any SearchRulesRepository,
        currentQuery: SearchQuery? = nil,
        onSelect: @escaping (SearchQuery) -> Void = { _ in }
    ) {
        _viewModel = StateObject(wrappedValue: SavedSearchesViewModel(repository: repository))
        self.repository = repository
        self.currentQuery = currentQuery
        self.onSelect = onSelect
    }

    public var body: some View {
        NavigationStack {
            List {
                if let currentQuery {
                    Section {
                        Button {
                            name = currentQuery.effectiveKeyword
                            showsNamePrompt = true
                        } label: {
                            Label("添加当前搜索", systemImage: "plus.circle.fill")
                        }
                        .disabled(currentQuery.validationMessage != nil)
                    } footer: {
                        Text("快速搜索会保存当前关键词、范围、分类、评分和页数条件。")
                    }
                }

                if viewModel.isLoading && viewModel.searches.isEmpty {
                    ProgressView("正在读取快速搜索…")
                } else if viewModel.searches.isEmpty {
                    ContentUnavailableView {
                        Label("暂无快速搜索", systemImage: "bookmark")
                    } description: {
                        Text("把常用搜索保存到这里，之后可以一键执行。")
                    }
                } else {
                    Section("已保存") {
                        ForEach(Array(viewModel.searches.enumerated()), id: \.offset) { _, search in
                            Button {
                                onSelect(SearchQuery(savedSearch: search))
                                dismiss()
                            } label: {
                                savedSearchRow(search)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in
                            Task { await viewModel.delete(at: offsets) }
                        }
                        .onMove { source, destination in
                            Task { await viewModel.move(from: source, to: destination) }
                        }
                    }
                }
            }
            .navigationTitle("快速搜索")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem {
                    NavigationLink {
                        SavedSearchesEditor(repository: repository)
                    } label: {
                        Label("管理", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .task {
                await viewModel.load()
            }
            .alert("添加快速搜索", isPresented: $showsNamePrompt) {
                TextField("名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") { saveCurrent() }
            } message: {
                Text("为当前搜索设置一个便于识别的名称。")
            }
            .alert("快速搜索", isPresented: errorBinding) {
                Button("确定") { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    private func savedSearchRow(_ search: SavedSearchRecord) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "bookmark.fill")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(search.name ?? "未命名搜索")
                    .font(.body.weight(.medium))
                Text(SearchQuery(savedSearch: search).summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Image(systemName: "play.circle")
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }

    private func saveCurrent() {
        guard let currentQuery, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            viewModel.errorMessage = "名称不能为空。"
            return
        }
        if let duplicate = viewModel.searches.first(where: {
            $0.name?.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }) {
            viewModel.errorMessage = "已有同名快速搜索：" + (duplicate.name ?? "") + "。"
            return
        }
        if viewModel.searches.contains(where: { SearchQuery(savedSearch: $0) == currentQuery }) {
            viewModel.errorMessage = "相同的搜索条件已经保存。"
            return
        }
        Task {
            _ = await viewModel.save(currentQuery.savedSearchRecord(name: name))
        }
    }
}

private extension SearchQuery {
    var summary: String {
        var values = [scope.title, effectiveKeyword]
        if categories.count != GalleryCategory.allCases.count {
            values.append("分类 " + String(categories.count) + " 个")
        }
        if let minimumRating { values.append("≥" + String(minimumRating) + " 星") }
        if let pageFrom, let pageTo { values.append("第 " + String(pageFrom) + "-" + String(pageTo) + " 页") }
        else if let pageFrom { values.append("第 " + String(pageFrom) + " 页起") }
        else if let pageTo { values.append("至第 " + String(pageTo) + " 页") }
        if !selectedTags.isEmpty { values.append("标签 " + String(selectedTags.count) + " 个") }
        return values.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
