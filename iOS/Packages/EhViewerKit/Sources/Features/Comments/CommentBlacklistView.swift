import Domain
import SwiftUI

public struct CommentBlacklistView: View {
    @StateObject private var viewModel: BlacklistViewModel

    private let repository: any SearchRulesRepository
    @State private var editingRecord: BlacklistRecord?
    @State private var isEditorPresented = false
    @State private var pendingDelete: BlacklistRecord?

    public init(repository: any SearchRulesRepository) {
        self.repository = repository
        _viewModel = StateObject(wrappedValue: BlacklistViewModel(repository: repository))
    }

    public var body: some View {
        Group {
            if viewModel.isLoading && viewModel.records.isEmpty {
                ProgressView("正在读取黑名单…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = viewModel.error, viewModel.records.isEmpty {
                ErrorPlaceholderView(error: error) {
                    Task { await viewModel.reload() }
                }
            } else if viewModel.filteredRecords.isEmpty {
                ContentUnavailableView {
                    Label(
                        viewModel.searchText.isEmpty ? "暂无黑名单" : "没有匹配的用户",
                        systemImage: "person.crop.circle.badge.xmark"
                    )
                } description: {
                    Text(viewModel.searchText.isEmpty ? "添加用户后，相关评论会在详情页隐藏。" : "尝试更换用户名或备注。")
                }
            } else {
                List {
                    ForEach(viewModel.filteredRecords, id: \.self) { record in
                        BlacklistRow(record: record)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                editingRecord = record
                                isEditorPresented = true
                            }
                            .contextMenu {
                                Button("编辑", systemImage: "pencil") {
                                    editingRecord = record
                                    isEditorPresented = true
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
        .navigationTitle("黑名单")
        .searchable(text: $viewModel.searchText, prompt: "搜索黑名单")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editingRecord = nil
                    isEditorPresented = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加黑名单")
            }
        }
        .task { await viewModel.loadIfNeeded() }
        .refreshable { await viewModel.reload() }
        .sheet(isPresented: $isEditorPresented) {
            BlacklistEditorView(initialRecord: editingRecord) { record in
                try await viewModel.save(record)
            }
        }
        .confirmationDialog(
            "确认删除这条黑名单？",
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
}

public typealias BlacklistView = CommentBlacklistView

private struct BlacklistRow: View {
    let record: BlacklistRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.xmark")
                .font(.title2)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text(record.username)
                    .font(.headline)
                if let reason = record.reason, !reason.isEmpty {
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let source = record.angryWith, !source.isEmpty {
                    Text("备注：" + source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let mode = record.mode {
                Text(mode == 0 ? "评论" : "其他")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
    }
}
