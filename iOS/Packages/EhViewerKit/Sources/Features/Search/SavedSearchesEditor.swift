import Domain
import SwiftUI

/// Dedicated management screen for deleting and reordering saved searches.
public struct SavedSearchesEditor: View {
    @StateObject private var viewModel: SavedSearchesViewModel

    public init(repository: any SearchRulesRepository) {
        _viewModel = StateObject(wrappedValue: SavedSearchesViewModel(repository: repository))
    }

    public var body: some View {
        List {
            ForEach(Array(viewModel.searches.enumerated()), id: \.offset) { _, search in
                Label(search.name ?? "未命名搜索", systemImage: "bookmark")
            }
            .onDelete { offsets in
                Task { await viewModel.delete(at: offsets) }
            }
            .onMove { source, destination in
                Task { await viewModel.move(from: source, to: destination) }
            }
        }
        .overlay {
            if viewModel.isLoading && viewModel.searches.isEmpty {
                ProgressView("正在读取…")
            } else if !viewModel.isLoading && viewModel.searches.isEmpty {
                ContentUnavailableView("暂无快速搜索", systemImage: "bookmark")
            }
        }
        .navigationTitle("管理快速搜索")
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .confirmationAction) {
                EditButton()
            }
            #endif
        }
        .task {
            await viewModel.load()
        }
        .alert("快速搜索", isPresented: errorBinding) {
            Button("确定") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }
}
