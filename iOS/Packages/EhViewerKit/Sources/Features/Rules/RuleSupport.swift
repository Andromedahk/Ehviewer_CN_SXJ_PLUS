import Domain
import Foundation
import SwiftUI

public enum FilterModeOption: Int, CaseIterable, Identifiable, Sendable {
    case title = 0
    case uploader = 1
    case tag = 2
    case tagNamespace = 3

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .title: "标题"
        case .uploader: "上传者"
        case .tag: "标签"
        case .tagNamespace: "标签命名空间"
        }
    }

    public static func option(for rawValue: Int) -> FilterModeOption? {
        Self(rawValue: rawValue)
    }
}

@MainActor
public final class FilterRulesViewModel: ObservableObject {
    @Published public private(set) var rules: [FilterRuleRecord] = []
    @Published public var searchText = ""
    @Published public private(set) var isLoading = false
    @Published public private(set) var error: AppError?

    private let repository: any SearchRulesRepository
    private var hasLoaded = false

    public init(repository: any SearchRulesRepository) {
        self.repository = repository
    }

    public var filteredRules: [FilterRuleRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return rules }
        return rules.filter { rule in
            let mode = FilterModeOption.option(for: rule.mode)?.title ?? "其他"
            return mode.localizedCaseInsensitiveContains(query)
                || (rule.text ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    public func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await reload()
    }

    public func reload() async {
        isLoading = true
        error = nil
        do {
            rules = try await repository.filterRules(enabledOnly: false)
            hasLoaded = true
        } catch {
            self.error = Self.map(error)
        }
        isLoading = false
    }

    public func save(_ rule: FilterRuleRecord) async throws {
        _ = try await repository.upsertFilterRule(rule)
        await reload()
    }

    public func setEnabled(_ rule: FilterRuleRecord, isEnabled: Bool) async {
        guard let id = rule.id else { return }
        do {
            _ = try await repository.setFilterRule(id: id, isEnabled: isEnabled)
            if let index = rules.firstIndex(where: { $0.id == id }) {
                rules[index].isEnabled = isEnabled
            }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func delete(_ rule: FilterRuleRecord) async {
        guard let id = rule.id else { return }
        do {
            if try await repository.deleteFilterRule(id: id) {
                rules.removeAll { $0.id == id }
            }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func clearError() {
        error = nil
    }

    private static func map(_ error: any Error) -> AppError {
        if let error = error as? AppError { return error }
        if error is CancellationError { return .cancelled }
        return .database(.unavailable)
    }
}

@MainActor
public final class BlacklistViewModel: ObservableObject {
    @Published public private(set) var records: [BlacklistRecord] = []
    @Published public var searchText = ""
    @Published public private(set) var isLoading = false
    @Published public private(set) var error: AppError?

    private let repository: any SearchRulesRepository
    private var hasLoaded = false

    public init(repository: any SearchRulesRepository) {
        self.repository = repository
    }

    public var filteredRecords: [BlacklistRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return records }
        return records.filter {
            [$0.username, $0.reason ?? "", $0.angryWith ?? ""]
                .joined(separator: " ")
                .localizedCaseInsensitiveContains(query)
        }
    }

    public func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await reload()
    }

    public func reload() async {
        isLoading = true
        error = nil
        do {
            records = try await repository.blacklist()
            hasLoaded = true
        } catch {
            self.error = Self.map(error)
        }
        isLoading = false
    }

    public func save(_ record: BlacklistRecord) async throws {
        _ = try await repository.upsertBlacklistRecord(record)
        await reload()
    }

    public func delete(_ record: BlacklistRecord) async {
        guard let id = record.id else { return }
        do {
            if try await repository.deleteBlacklistRecord(id: id) {
                records.removeAll { $0.id == id }
            }
        } catch {
            self.error = Self.map(error)
        }
    }

    public func clearError() {
        error = nil
    }

    private static func map(_ error: any Error) -> AppError {
        if let error = error as? AppError { return error }
        if error is CancellationError { return .cancelled }
        return .database(.unavailable)
    }
}

public struct FilterRuleEditorView: View {
    @Environment(\.dismiss) private var dismiss

    private let initialRule: FilterRuleRecord?
    private let onSave: (FilterRuleRecord) async throws -> Void

    @State private var mode: Int
    @State private var text: String
    @State private var isEnabled: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?

    public init(
        initialRule: FilterRuleRecord?,
        onSave: @escaping (FilterRuleRecord) async throws -> Void
    ) {
        self.initialRule = initialRule
        self.onSave = onSave
        _mode = State(initialValue: initialRule?.mode ?? FilterModeOption.tag.rawValue)
        _text = State(initialValue: initialRule?.text ?? "")
        _isEnabled = State(initialValue: initialRule?.isEnabled ?? true)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("规则") {
                    Picker("匹配类型", selection: $mode) {
                        ForEach(FilterModeOption.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    }
                    TextField("要过滤的内容", text: $text)
                    Toggle("启用规则", isOn: $isEnabled)
                }

                Section {
                    Text("标题和标签规则按 Android 的过滤器语义匹配；标签命名空间只填写命名空间本身，例如 artist。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(initialRule == nil ? "添加过滤规则" : "编辑过滤规则")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
            .alert("无法保存", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() async {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else {
            errorMessage = "过滤内容不能为空。"
            return
        }
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await onSave(
                FilterRuleRecord(
                    id: initialRule?.id,
                    mode: mode,
                    text: cleanText,
                    isEnabled: isEnabled
                )
            )
            dismiss()
        } catch {
            errorMessage = localLibraryErrorMessage(error)
        }
    }
}

public struct BlacklistEditorView: View {
    @Environment(\.dismiss) private var dismiss

    private let initialRecord: BlacklistRecord?
    private let onSave: (BlacklistRecord) async throws -> Void

    @State private var username: String
    @State private var reason: String
    @State private var angryWith: String
    @State private var addedAt: String
    @State private var mode: Int
    @State private var isSaving = false
    @State private var errorMessage: String?

    public init(
        initialRecord: BlacklistRecord?,
        onSave: @escaping (BlacklistRecord) async throws -> Void
    ) {
        self.initialRecord = initialRecord
        self.onSave = onSave
        _username = State(initialValue: initialRecord?.username ?? "")
        _reason = State(initialValue: initialRecord?.reason ?? "")
        _angryWith = State(initialValue: initialRecord?.angryWith ?? "")
        _addedAt = State(initialValue: initialRecord?.addedAt ?? "")
        _mode = State(initialValue: initialRecord?.mode ?? -1)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("用户") {
                    TextField("用户名", text: $username)
                    TextField("原因（可选）", text: $reason)
                    TextField("来源或备注（可选）", text: $angryWith)
                }

                Section("匹配范围") {
                    Picker("模式", selection: $mode) {
                        Text("默认").tag(-1)
                        Text("评论用户").tag(0)
                        Text("其他").tag(1)
                    }
                    TextField("添加时间（可选）", text: $addedAt)
                }

                Section {
                    Text("黑名单会在解析评论时隐藏匹配用户；删除后立即恢复显示。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(initialRecord == nil ? "添加黑名单" : "编辑黑名单")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
            .alert("无法保存", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("确定") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func save() async {
        let cleanUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUsername.isEmpty else {
            errorMessage = "用户名不能为空。"
            return
        }
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await onSave(
                BlacklistRecord(
                    id: initialRecord?.id,
                    username: cleanUsername,
                    reason: optionalText(reason),
                    angryWith: optionalText(angryWith),
                    addedAt: optionalText(addedAt),
                    mode: mode < 0 ? nil : mode
                )
            )
            dismiss()
        } catch {
            errorMessage = localLibraryErrorMessage(error)
        }
    }
}

private func optionalText(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}
