import Domain
import SwiftUI

struct LocalTagSearchSheet: View {
    @ObservedObject var viewModel: DownloadManagementViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("标签条件") {
                    TextField("例如：artist:abc  language:chinese", text: $query, axis: .vertical)
                        .onSubmit { search() }
                }
                Section {
                    Text("支持不完整词和“命名空间:标签”匹配；用两个空格或换行分隔多个条件，结果需同时满足全部条件。搜索只读取本地索引，不扫描图片目录或 SMB。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if viewModel.localTagMatches != nil {
                    Section("当前结果") {
                        LabeledContent("匹配下载", value: "\(viewModel.localTagMatches?.count ?? 0) 个")
                        Button("清除本地标签搜索", role: .destructive) {
                            viewModel.clearLocalTagSearch()
                            query = ""
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("搜索本地标签")
            .onAppear { query = viewModel.localTagSearchQuery }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("搜索") { search() }
                        .disabled(
                            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || viewModel.isSearchingLocalTags
                        )
                }
            }
            .overlay {
                if viewModel.isSearchingLocalTags {
                    ProgressView("正在查询本地索引…")
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    private func search() {
        let value = query
        Task {
            if await viewModel.searchLocalTags(value) { dismiss() }
        }
    }
}

struct LocalTagUpdateView: View {
    @ObservedObject var viewModel: DownloadManagementViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var pendingMode: LocalTagUpdateMode?
    @State private var confirmingTermination = false

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                Section {
                    Button("只补齐缺少标签的下载", systemImage: "tag.badge.plus") {
                        pendingMode = .missingOnly
                    }
                    Button("重新更新全部下载", systemImage: "arrow.triangle.2.circlepath") {
                        pendingMode = .all
                    }
                } header: {
                    Text("开始新任务")
                } footer: {
                    Text("任务按批次从站点获取标签，并在每个下载完成后保存检查点。退出应用后可从上次位置继续。")
                }
                if let snapshot = viewModel.localTagUpdate,
                   [.running, .paused, .failed].contains(snapshot.state) {
                    Section("任务控制") {
                        if snapshot.state == .running {
                            Button("暂停", systemImage: "pause.fill") {
                                Task { await viewModel.pauseLocalTagUpdate() }
                            }
                        } else {
                            Button("继续", systemImage: "play.fill") {
                                Task { await viewModel.resumeLocalTagUpdate() }
                            }
                        }
                        Button("终止任务", systemImage: "stop.fill", role: .destructive) {
                            confirmingTermination = true
                        }
                    }
                }
            }
            .navigationTitle("更新本地标签")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                pendingMode == .all ? "重新更新全部下载的标签？" : "补齐缺少的下载标签？",
                isPresented: startConfirmationBinding,
                titleVisibility: .visible
            ) {
                Button("开始更新") {
                    guard let mode = pendingMode else { return }
                    pendingMode = nil
                    Task { await viewModel.startLocalTagUpdate(mode: mode) }
                }
                Button("取消", role: .cancel) { pendingMode = nil }
            }
            .confirmationDialog(
                "终止后会保留已经写入的标签，但这个任务不能继续。",
                isPresented: $confirmingTermination,
                titleVisibility: .visible
            ) {
                Button("终止任务", role: .destructive) {
                    Task { await viewModel.terminateLocalTagUpdate() }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        Section("当前任务") {
            if let snapshot = viewModel.localTagUpdate {
                LabeledContent("范围", value: snapshot.mode == .all ? "全部下载" : "仅缺少标签")
                LabeledContent("状态", value: stateTitle(snapshot.state))
                ProgressView(value: snapshot.fractionCompleted) {
                    Text("\(snapshot.completed) / \(snapshot.total)")
                }
                if let gid = snapshot.currentGID {
                    LabeledContent("正在处理", value: "GID \(gid)")
                }
                if snapshot.statusTagged > 0 {
                    LabeledContent("异常状态标签", value: "\(snapshot.statusTagged) 个")
                }
                if let message = snapshot.errorMessage, !message.isEmpty {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } else {
                Text("尚未创建更新任务。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var startConfirmationBinding: Binding<Bool> {
        Binding(
            get: { pendingMode != nil },
            set: { if !$0 { pendingMode = nil } }
        )
    }

    private func stateTitle(_ state: LocalTagUpdateState) -> String {
        switch state {
        case .running: "运行中"
        case .paused: "已暂停"
        case .failed: "失败，可继续"
        case .completed: "已完成"
        case .terminated: "已终止"
        }
    }
}
