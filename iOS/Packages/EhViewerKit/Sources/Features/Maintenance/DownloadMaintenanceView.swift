import Domain
import SwiftUI

@MainActor
final class DownloadMaintenanceViewModel: ObservableObject {
    @Published private(set) var report: DownloadMaintenanceReport?
    @Published private(set) var isWorking = false
    @Published private(set) var lastResult: DownloadMaintenanceResult?
    @Published private(set) var error: AppError?

    private let controller: any DownloadMaintenanceControlling

    init(controller: any DownloadMaintenanceControlling) {
        self.controller = controller
    }

    func inspect() async {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            report = try await controller.inspectDownloadStorage()
        } catch {
            self.error = Self.map(error)
        }
    }

    func perform(_ action: DownloadMaintenanceAction) async {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            let result = switch action {
            case .restoreMissingItems:
                try await controller.restoreMissingDownloads()
            case .cleanRedundantDirectories:
                try await controller.cleanRedundantDownloads()
            case .repairInvalidDownloads:
                try await controller.repairInvalidDownloads()
            case .repairDirectoryBindings:
                try await controller.repairDownloadDirectoryBindings()
            }
            lastResult = result
            report = result.report
        } catch {
            self.error = Self.map(error)
        }
    }

    func clearError() { error = nil }

    private static func map(_ error: any Error) -> AppError {
        if let error = error as? AppError { return error }
        if error is CancellationError { return .cancelled }
        return .file(.notReadable)
    }
}

struct DownloadMaintenanceView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: DownloadMaintenanceViewModel
    @State private var pendingAction: DownloadMaintenanceAction?

    init(controller: any DownloadMaintenanceControlling) {
        _viewModel = StateObject(wrappedValue: DownloadMaintenanceViewModel(controller: controller))
    }

    var body: some View {
        NavigationStack {
            Form {
                overviewSection
                actionSection
                issueSection
            }
            .navigationTitle("下载恢复与清理")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("重新检查", systemImage: "arrow.clockwise") {
                        Task { await viewModel.inspect() }
                    }
                    .disabled(viewModel.isWorking)
                }
            }
            .task {
                if viewModel.report == nil { await viewModel.inspect() }
            }
            .overlay {
                if viewModel.isWorking {
                    ProgressView("正在核对下载目录…")
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .confirmationDialog(
                confirmationTitle,
                isPresented: pendingActionBinding,
                titleVisibility: .visible
            ) {
                if let action = pendingAction {
                    Button(actionButtonTitle(action), role: actionRole(action)) {
                        pendingAction = nil
                        Task { await viewModel.perform(action) }
                    }
                }
                Button("取消", role: .cancel) { pendingAction = nil }
            } message: {
                Text(confirmationMessage)
            }
            .alert("下载维护失败", isPresented: errorBinding) {
                Button("好", role: .cancel) { viewModel.clearError() }
            } message: {
                Text(viewModel.error.map { ErrorPresenter.presentation(for: $0).message }
                    ?? "请稍后重新检查。")
            }
        }
    }

    @ViewBuilder
    private var overviewSection: some View {
        Section("检查结果") {
            if let report = viewModel.report {
                LabeledContent("下载列表", value: "\(report.downloadCount) 项")
                LabeledContent("本地目录", value: "\(report.directoryCount) 个")
                LabeledContent("发现问题", value: "\(report.issues.count) 个")
                if report.reclaimableByteCount > 0 {
                    LabeledContent(
                        "可清理空间",
                        value: ByteCountFormatter.string(
                            fromByteCount: report.reclaimableByteCount,
                            countStyle: .file
                        )
                    )
                }
                if report.issues.isEmpty {
                    Label("下载列表、目录和检查点一致", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            } else {
                Text("尚未检查。")
                    .foregroundStyle(.secondary)
            }
            if let result = viewModel.lastResult {
                Text("上次操作完成，共处理 \(result.changedCount) 项。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        Section {
            Button("恢复遗失的下载项", systemImage: "arrow.uturn.backward.circle") {
                pendingAction = .restoreMissingItems
            }
            .disabled(count(.missingDownloadItem) == 0 || viewModel.isWorking)

            Button("修复目录绑定", systemImage: "link.badge.plus") {
                pendingAction = .repairDirectoryBindings
            }
            .disabled(count(.directoryBindingMismatch) == 0 || viewModel.isWorking)

            Button("检查并修复无效下载", systemImage: "cross.case") {
                pendingAction = .repairInvalidDownloads
            }
            .disabled(invalidIssueCount == 0 || viewModel.isWorking)

            Button("清除冗余目录", systemImage: "trash", role: .destructive) {
                pendingAction = .cleanRedundantDirectories
            }
            .disabled(count(.redundantDirectory) == 0 || viewModel.isWorking)
        } header: {
            Text("处理")
        } footer: {
            Text("可恢复项目不会被当作冗余删除。SMB 绑定不会在离线时改写；本地删除会保存检查点，中断后可自动完成。")
        }
    }

    @ViewBuilder
    private var issueSection: some View {
        if let issues = viewModel.report?.issues, !issues.isEmpty {
            Section("问题明细") {
                ForEach(issues) { issue in
                    VStack(alignment: .leading, spacing: 5) {
                        Label(issueTitle(issue.kind), systemImage: issueIcon(issue.kind))
                            .font(.subheadline.weight(.semibold))
                        if let gid = issue.gid {
                            Text("GID \(gid)" + (issue.directoryName.map { " · \($0)" } ?? ""))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else if let directoryName = issue.directoryName {
                            Text(directoryName)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Text(issue.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let expected = issue.expectedPageCount,
                           let actual = issue.actualPageCount {
                            Text("应有 \(expected) 页，实际 \(actual) 页")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private var invalidIssueCount: Int {
        count(.missingDirectory) + count(.invalidMetadata)
            + count(.inconsistentPageCount) + count(.interruptedDownload)
    }

    private func count(_ kind: DownloadMaintenanceIssueKind) -> Int {
        viewModel.report?.count(kind) ?? 0
    }

    private var pendingActionBinding: Binding<Bool> {
        Binding(
            get: { pendingAction != nil },
            set: { if !$0 { pendingAction = nil } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.error != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }

    private var confirmationTitle: String {
        guard let action = pendingAction else { return "确认操作" }
        return switch action {
        case .restoreMissingItems: "恢复可识别的下载项？"
        case .cleanRedundantDirectories: "清除冗余下载目录？"
        case .repairInvalidDownloads: "修复无效下载？"
        case .repairDirectoryBindings: "修复本地目录绑定？"
        }
    }

    private var confirmationMessage: String {
        guard let action = pendingAction else { return "" }
        return switch action {
        case .restoreMissingItems:
            "将从队列检查点或阅读元数据重建列表项，并尽量联网补齐图库信息。"
        case .cleanRedundantDirectories:
            "只会删除没有列表项、没有队列检查点且无法恢复的已识别目录。此操作不可撤销。"
        case .repairInvalidDownloads:
            "损坏或页数不一致的完成项会清除残缺图片并重置为未完成，正常完成项不会改变。"
        case .repairDirectoryBindings:
            "将旧目录规范化为当前布局并重建本地绑定，不会改写 SMB 绑定。"
        }
    }

    private func actionButtonTitle(_ action: DownloadMaintenanceAction) -> String {
        switch action {
        case .restoreMissingItems: "恢复"
        case .cleanRedundantDirectories: "清除"
        case .repairInvalidDownloads: "检查并修复"
        case .repairDirectoryBindings: "修复绑定"
        }
    }

    private func actionRole(_ action: DownloadMaintenanceAction) -> ButtonRole? {
        switch action {
        case .cleanRedundantDirectories, .repairInvalidDownloads: .destructive
        case .restoreMissingItems, .repairDirectoryBindings: nil
        }
    }

    private func issueTitle(_ kind: DownloadMaintenanceIssueKind) -> String {
        switch kind {
        case .missingDownloadItem: "可恢复的遗失项目"
        case .redundantDirectory: "冗余目录"
        case .missingDirectory: "下载目录遗失"
        case .directoryBindingMismatch: "目录绑定不一致"
        case .invalidMetadata: "阅读元数据无效"
        case .inconsistentPageCount: "完成页数不一致"
        case .interruptedDownload: "中断状态未收敛"
        }
    }

    private func issueIcon(_ kind: DownloadMaintenanceIssueKind) -> String {
        switch kind {
        case .missingDownloadItem: "arrow.uturn.backward.circle"
        case .redundantDirectory: "trash"
        case .missingDirectory: "folder.badge.questionmark"
        case .directoryBindingMismatch: "link.badge.plus"
        case .invalidMetadata: "doc.badge.ellipsis"
        case .inconsistentPageCount: "photo.stack"
        case .interruptedDownload: "exclamationmark.arrow.triangle.2.circlepath"
        }
    }
}
