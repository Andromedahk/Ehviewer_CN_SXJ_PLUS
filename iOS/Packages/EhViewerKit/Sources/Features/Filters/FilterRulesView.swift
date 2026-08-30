import Domain
import SwiftUI

public struct FilterRulesView: View {
    @StateObject private var viewModel: FilterRulesViewModel

    private let repository: any SearchRulesRepository
    @State private var editingRule: FilterRuleRecord?
    @State private var isEditorPresented = false
    @State private var pendingDelete: FilterRuleRecord?

    public init(repository: any SearchRulesRepository) {
        self.repository = repository
        _viewModel = StateObject(wrappedValue: FilterRulesViewModel(repository: repository))
    }

    public var body: some View {
        Group {
            if viewModel.isLoading && viewModel.rules.isEmpty {
                ProgressView("正在读取过滤规则…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = viewModel.error, viewModel.rules.isEmpty {
                ErrorPlaceholderView(error: error) {
                    Task { await viewModel.reload() }
                }
            } else if viewModel.filteredRules.isEmpty {
                ContentUnavailableView {
                    Label(
                        viewModel.searchText.isEmpty ? "暂无过滤规则" : "没有匹配的规则",
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                } description: {
                    Text(viewModel.searchText.isEmpty ? "添加规则后，列表会自动排除匹配内容。" : "尝试更换搜索词。")
                }
            } else {
                List {
                    ForEach(viewModel.filteredRules, id: \.self) { rule in
                        FilterRuleRow(
                            rule: rule,
                            onToggle: { enabled in
                                Task { await viewModel.setEnabled(rule, isEnabled: enabled) }
                            }
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            editingRule = rule
                            isEditorPresented = true
                        }
                        .contextMenu {
                            Button("编辑", systemImage: "pencil") {
                                editingRule = rule
                                isEditorPresented = true
                            }
                            Button("删除", systemImage: "trash", role: .destructive) {
                                pendingDelete = rule
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("过滤规则")
        .searchable(text: $viewModel.searchText, prompt: "搜索过滤规则")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editingRule = nil
                    isEditorPresented = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加过滤规则")
            }
        }
        .task { await viewModel.loadIfNeeded() }
        .refreshable { await viewModel.reload() }
        .sheet(isPresented: $isEditorPresented) {
            FilterRuleEditorView(initialRule: editingRule) { rule in
                try await viewModel.save(rule)
            }
        }
        .confirmationDialog(
            "确认删除这条过滤规则？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )
        ) {
            Button("删除", role: .destructive) {
                guard let rule = pendingDelete else { return }
                pendingDelete = nil
                Task { await viewModel.delete(rule) }
            }
            Button("取消", role: .cancel) {}
        }
        .alert(
            "资料库操作失败",
            isPresented: Binding(
                get: { viewModel.error != nil && !viewModel.rules.isEmpty },
                set: { if !$0 { viewModel.clearError() } }
            )
        ) {
            Button("确定") { viewModel.clearError() }
        } message: {
            Text(viewModel.error.map { localLibraryErrorMessage($0) } ?? "")
        }
    }
}

private struct FilterRuleRow: View {
    let rule: FilterRuleRecord
    let onToggle: @Sendable (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            if rule.isEnabled {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
            } else {
                Image(systemName: "pause.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.text ?? "未命名规则")
                    .font(.headline)
                    .lineLimit(2)
                Text(FilterModeOption.option(for: rule.mode)?.title ?? "其他")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("启用", isOn: Binding(
                get: { rule.isEnabled },
                set: { enabled in onToggle(enabled) }
            ))
            .labelsHidden()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
