import Domain
import SwiftUI

@MainActor
private final class NASIntegrityViewModel: ObservableObject {
    @Published private(set) var snapshot: NASIntegritySnapshot?
    @Published private(set) var busyIssueID: UUID?
    @Published private(set) var isPerformingScanAction = false
    @Published private(set) var error: AppError?

    private let controller: any NASIntegrityControlling

    init(controller: any NASIntegrityControlling) {
        self.controller = controller
    }

    func restoreSnapshot() async { snapshot = await controller.snapshot() }

    func observeUpdates() async {
        for await value in await controller.updates() {
            if Task.isCancelled { return }
            snapshot = value
        }
    }

    func start(profileID: String) async {
        await performScanAction { try await controller.start(profileID: profileID) }
    }

    func cancel() async {
        guard !isPerformingScanAction else { return }
        isPerformingScanAction = true
        await controller.cancel()
        isPerformingScanAction = false
    }

    func deleteIssue(id: UUID) async {
        await performIssueAction(id: id) { try await controller.deleteIssue(id: id) }
    }

    func redownloadIssue(id: UUID) async {
        await performIssueAction(id: id) { try await controller.redownloadIssue(id: id) }
    }

    func skipIssue(id: UUID) async {
        await performIssueAction(id: id) { try await controller.skipIssue(id: id) }
    }

    func clearError() { error = nil }

    private func performScanAction(_ operation: () async throws -> Void) async {
        guard !isPerformingScanAction else { return }
        isPerformingScanAction = true
        error = nil
        defer { isPerformingScanAction = false }
        do {
            try await operation()
        } catch let value as AppError {
            error = value
        } catch {
            self.error = .file(.notReadable)
        }
    }

    private func performIssueAction(
        id: UUID,
        operation: () async throws -> Void
    ) async {
        guard busyIssueID == nil else { return }
        busyIssueID = id
        error = nil
        defer { busyIssueID = nil }
        do {
            try await operation()
        } catch let value as AppError {
            error = value
        } catch {
            self.error = .file(.notWritable)
        }
    }
}

public struct NASIntegrityView: View {
    private enum RepairAction: String {
        case delete
        case redownload
        case skip
    }

    private struct PendingRepair: Identifiable {
        var action: RepairAction
        var issue: NASIntegrityIssue
        var id: String { "\(action.rawValue)-\(issue.id.uuidString)" }
    }

    private let storage: any SMBStorageManaging
    @StateObject private var viewModel: NASIntegrityViewModel
    @State private var profiles: [SMBStorageProfile] = []
    @State private var selectedProfileID = ""
    @State private var showsStartConfirmation = false
    @State private var pendingRepair: PendingRepair?

    public init(
        storage: any SMBStorageManaging,
        integrity: any NASIntegrityControlling
    ) {
        self.storage = storage
        _viewModel = StateObject(wrappedValue: NASIntegrityViewModel(controller: integrity))
    }

    public var body: some View {
        List {
            profileSection
            if let snapshot = viewModel.snapshot {
                summarySection(snapshot)
                issuesSection(snapshot)
            }
            actionSection
            explanationSection
        }
        .navigationTitle("NAS 完整性检测")
        .task {
            await viewModel.restoreSnapshot()
            profiles = await storage.smbProfiles()
            selectedProfileID = viewModel.snapshot?.profileID ?? profiles.first?.id ?? ""
            await viewModel.observeUpdates()
        }
        .confirmationDialog(
            "开始只读检测？",
            isPresented: $showsStartConfirmation,
            titleVisibility: .visible
        ) {
            Button("开始检测") {
                Task { await viewModel.start(profileID: selectedProfileID) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将以本地已完成下载、.ehviewer 和 .storage.json 为基准，读取 NAS 目录及原图数量；检测本身不会修改文件。")
        }
        .confirmationDialog(
            repairTitle,
            isPresented: repairDialogBinding,
            titleVisibility: .visible
        ) {
            if let pendingRepair {
                Button(repairButtonTitle(pendingRepair.action), role: repairRole(pendingRepair.action)) {
                    perform(pendingRepair)
                }
            }
            Button("取消", role: .cancel) { pendingRepair = nil }
        } message: {
            Text(repairMessage)
        }
        .alert("NAS 完整性操作失败", isPresented: errorBinding) {
            Button("好", role: .cancel) { viewModel.clearError() }
        } message: {
            Text(viewModel.error.map { ErrorPresenter.presentation(for: $0).message }
                 ?? "请检查 NAS、网络和画廊状态后重试。")
        }
    }

    private var profileSection: some View {
        Section("检测范围") {
            Picker("NAS 配置", selection: $selectedProfileID) {
                ForEach(profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .disabled(viewModel.snapshot?.state == .running || profiles.isEmpty)
        }
    }

    private func summarySection(_ snapshot: NASIntegritySnapshot) -> some View {
        Section("检测结果") {
            if snapshot.state == .running {
                ProgressView(value: snapshot.fractionCompleted)
            }
            LabeledContent("本地 NAS 画廊", value: String(snapshot.expectedGalleryCount))
            LabeledContent("NAS 画廊目录", value: String(snapshot.nasGalleryCount))
            LabeledContent(
                "已检测",
                value: "\(snapshot.checkedGalleryCount) / \(snapshot.expectedGalleryCount)"
            )
            LabeledContent("问题", value: String(snapshot.issues.count))
            Label(scanStateTitle(snapshot), systemImage: scanStateIcon(snapshot.state))
                .foregroundStyle(scanStateColor(snapshot.state))
            if let message = snapshot.errorMessage, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(snapshot.state == .failed ? .red : .secondary)
            }
        }
    }

    @ViewBuilder
    private func issuesSection(_ snapshot: NASIntegritySnapshot) -> some View {
        if !snapshot.issues.isEmpty {
            Section("问题项") {
                ForEach(snapshot.issues) { issue in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("GID \(issue.gid)")
                                .font(.headline.monospacedDigit())
                            Spacer()
                            if viewModel.busyIssueID == issue.id {
                                ProgressView()
                            } else {
                                Text(issueStatusTitle(issue.status))
                                    .font(.caption)
                                    .foregroundStyle(issueStatusColor(issue.status))
                            }
                        }
                        if let title = issue.gallery?.title, !title.isEmpty {
                            Text(title).font(.subheadline).lineLimit(2)
                        }
                        Text(issue.reasons.map(reasonTitle).joined(separator: "、"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(directorySummary(issue))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(originalSummary(issue))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let error = issue.repairError, !error.isEmpty {
                            Text("修复错误：\(error)")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        if issue.isActionable {
                            HStack {
                                Button("删除问题项", role: .destructive) {
                                    pendingRepair = PendingRepair(action: .delete, issue: issue)
                                }
                                if issue.expectedEntry {
                                    Button("从 EH 重下") {
                                        pendingRepair = PendingRepair(action: .redownload, issue: issue)
                                    }
                                }
                                if issue.status == .repairFailed {
                                    Button("跳过") {
                                        pendingRepair = PendingRepair(action: .skip, issue: issue)
                                    }
                                }
                            }
                            .font(.caption)
                            .disabled(viewModel.busyIssueID != nil)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var actionSection: some View {
        Section("操作") {
            if viewModel.snapshot?.state == .running {
                Button("停止检测", systemImage: "stop.circle", role: .destructive) {
                    Task { await viewModel.cancel() }
                }
            } else {
                Button("开始完整性检测", systemImage: "checkmark.shield") {
                    showsStartConfirmation = true
                }
                .disabled(selectedProfileID.isEmpty || profiles.isEmpty)
            }
        }
        .disabled(viewModel.isPerformingScanAction || viewModel.busyIssueID != nil)
    }

    private var explanationSection: some View {
        Section("修复规则") {
            Label("删除会先持久化任务；NAS 在线后目录移入 DEL，离线任务会自动重试。", systemImage: "trash.slash")
            Label("重新下载会先验证 EH 画廊可访问，再移动损坏目录，并固定回原 NAS 配置。", systemImage: "arrow.clockwise.icloud")
            Label("扫描报告和逐项修复状态会持久化；应用退出不会丢失已发现的问题。", systemImage: "doc.badge.clock")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.error != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }

    private var repairDialogBinding: Binding<Bool> {
        Binding(
            get: { pendingRepair != nil },
            set: { if !$0 { pendingRepair = nil } }
        )
    }

    private var repairTitle: String {
        guard let action = pendingRepair?.action else { return "处理问题项？" }
        return switch action {
        case .delete: "删除问题项？"
        case .redownload: "从 EH 重新下载？"
        case .skip: "跳过该问题？"
        }
    }

    private var repairMessage: String {
        guard let repair = pendingRepair else { return "" }
        return switch repair.action {
        case .delete:
            "先持久化画廊 \(repair.issue.gid) 的 NAS 删除任务，再删除本地记录；离线时稍后移入 DEL。"
        case .redownload:
            "先验证画廊 \(repair.issue.gid) 可访问；成功后才移动损坏原图并重新加入下载队列。"
        case .skip:
            "该问题会保留在报告中并标记为已跳过。"
        }
    }

    private func perform(_ repair: PendingRepair) {
        pendingRepair = nil
        Task {
            switch repair.action {
            case .delete: await viewModel.deleteIssue(id: repair.issue.id)
            case .redownload: await viewModel.redownloadIssue(id: repair.issue.id)
            case .skip: await viewModel.skipIssue(id: repair.issue.id)
            }
        }
    }

    private func repairButtonTitle(_ action: RepairAction) -> String {
        switch action {
        case .delete: "排队并删除记录"
        case .redownload: "验证并重新下载"
        case .skip: "标记为已跳过"
        }
    }

    private func repairRole(_ action: RepairAction) -> ButtonRole? {
        action == .delete ? .destructive : nil
    }

    private func scanStateTitle(_ snapshot: NASIntegritySnapshot) -> String {
        switch snapshot.state {
        case .running: "正在检测"
        case .completed: snapshot.issues.isEmpty ? "NAS 与本地元数据一致" : "检测完成，请处理问题项"
        case .failed: "检测失败"
        case .cancelled: "检测已停止"
        }
    }

    private func scanStateIcon(_ state: NASIntegrityScanState) -> String {
        switch state {
        case .running: "magnifyingglass.circle.fill"
        case .completed: "checkmark.shield.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "stop.circle.fill"
        }
    }

    private func scanStateColor(_ state: NASIntegrityScanState) -> Color {
        switch state {
        case .running: .accentColor
        case .completed: .green
        case .failed: .red
        case .cancelled: .orange
        }
    }

    private func reasonTitle(_ reason: NASIntegrityIssueReason) -> String {
        switch reason {
        case .missingDirectory: "NAS 目录缺失"
        case .directoryNameMismatch: "目录名不一致"
        case .originalCountMismatch: "原图数量不一致"
        case .invalidPageManifest: ".ehviewer 缺失或无效"
        case .invalidStorageManifest: ".storage.json 缺失或无效"
        case .extraDirectory: "NAS 多余目录"
        case .unreadableDirectory: "NAS 目录无法读取"
        }
    }

    private func issueStatusTitle(_ status: NASIntegrityIssueStatus) -> String {
        switch status {
        case .open: "等待处理"
        case .checkingEH: "正在验证 EH"
        case .redownloading: "已加入下载队列"
        case .repairFailed: "修复失败"
        case .resolved: "已解决"
        case .skipped: "已跳过"
        case .deleteFailed: "删除失败"
        }
    }

    private func issueStatusColor(_ status: NASIntegrityIssueStatus) -> Color {
        switch status {
        case .open: .orange
        case .checkingEH: .accentColor
        case .redownloading: .blue
        case .repairFailed, .deleteFailed: .red
        case .resolved: .green
        case .skipped: .secondary
        }
    }

    private func directorySummary(_ issue: NASIntegrityIssue) -> String {
        "预期目录：\(issue.expectedDirectory ?? "-") · NAS：\(issue.actualDirectory ?? "-")"
    }

    private func originalSummary(_ issue: NASIntegrityIssue) -> String {
        "原图：预期 \(issue.expectedOriginalCount.map(String.init) ?? "-") / 实际 \(issue.actualOriginalCount.map(String.init) ?? "-")"
    }
}
