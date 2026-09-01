import Domain
import SwiftUI

@MainActor
private final class StorageMigrationViewModel: ObservableObject {
    @Published private(set) var snapshot: StorageMigrationSnapshot?
    @Published private(set) var isPerformingAction = false
    @Published private(set) var error: AppError?

    private let controller: any StorageMigrationControlling

    init(controller: any StorageMigrationControlling) {
        self.controller = controller
    }

    func restoreSnapshot() async {
        snapshot = await controller.snapshot()
    }

    func observeUpdates() async {
        for await value in await controller.updates() {
            if Task.isCancelled { return }
            snapshot = value
        }
    }

    func start(_ request: StorageMigrationRequest) async {
        await perform { try await controller.start(request) }
    }

    func pause() async {
        await performNonthrowing { await controller.pause() }
    }

    func resume() async {
        await perform { try await controller.resume() }
    }

    func cancel() async {
        await performNonthrowing { await controller.cancel() }
    }

    func skip() async {
        await perform { try await controller.skipFailedGallery() }
    }

    func clearError() { error = nil }

    private func perform(_ operation: () async throws -> Void) async {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        error = nil
        defer { isPerformingAction = false }
        do {
            try await operation()
        } catch let value as AppError {
            error = value
        } catch is CancellationError {
            error = .cancelled
        } catch {
            self.error = .file(.notReadable)
        }
    }

    private func performNonthrowing(_ operation: () async -> Void) async {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        error = nil
        await operation()
        isPerformingAction = false
    }
}

public struct StorageMigrationView: View {
    private let storage: any SMBStorageManaging
    @StateObject private var viewModel: StorageMigrationViewModel
    @State private var profiles: [SMBStorageProfile] = []
    @State private var selectedProfileID = ""
    @State private var direction = StorageMigrationDirection.localToSMB
    @State private var automaticallySkipsInvalid = true
    @State private var showsStartConfirmation = false
    @State private var showsCancelConfirmation = false

    public init(
        storage: any SMBStorageManaging,
        migration: any StorageMigrationControlling
    ) {
        self.storage = storage
        _viewModel = StateObject(wrappedValue: StorageMigrationViewModel(controller: migration))
    }

    public var body: some View {
        Form {
            configurationSection
            if let snapshot = viewModel.snapshot {
                progressSection(snapshot)
                gallerySection(snapshot)
            }
            controlSection
            safetySection
        }
        .navigationTitle("本地与 NAS 迁移")
        .task {
            await viewModel.restoreSnapshot()
            profiles = await storage.smbProfiles()
            if selectedProfileID.isEmpty {
                selectedProfileID = viewModel.snapshot?.request.smbProfileID
                    ?? profiles.first?.id ?? ""
            }
            if let request = viewModel.snapshot?.request {
                direction = request.direction
                automaticallySkipsInvalid = request.automaticallySkipsInvalidGalleries
            }
            await viewModel.observeUpdates()
        }
        .confirmationDialog(
            "开始迁移？",
            isPresented: $showsStartConfirmation,
            titleVisibility: .visible
        ) {
            Button("开始") {
                Task {
                    await viewModel.start(StorageMigrationRequest(
                        direction: direction,
                        smbProfileID: selectedProfileID,
                        automaticallySkipsInvalidGalleries: automaticallySkipsInvalid
                    ))
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("迁移会先暂停未完成下载，并逐个画廊复制、切换存储绑定、清理源原图。")
        }
        .confirmationDialog(
            "取消迁移任务？",
            isPresented: $showsCancelConfirmation,
            titleVisibility: .visible
        ) {
            Button("取消任务", role: .destructive) {
                Task { await viewModel.cancel() }
            }
            Button("保留任务", role: .cancel) {}
        } message: {
            Text("已经完成的画廊不会回滚；当前未提交的临时文件会停止使用，重新建立任务仍可幂等复用已验证文件。")
        }
        .alert("迁移操作失败", isPresented: errorBinding) {
            Button("好", role: .cancel) { viewModel.clearError() }
        } message: {
            Text(viewModel.error.map { ErrorPresenter.presentation(for: $0).message }
                ?? "请检查存储状态后重试。")
        }
    }

    private var configurationSection: some View {
        Section("迁移范围") {
            Picker("方向", selection: $direction) {
                Text("本机 → NAS").tag(StorageMigrationDirection.localToSMB)
                Text("NAS → 本机").tag(StorageMigrationDirection.smbToLocal)
            }
            .pickerStyle(.segmented)
            .disabled(configurationIsLocked)

            Picker("NAS 配置", selection: $selectedProfileID) {
                ForEach(profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .disabled(configurationIsLocked || profiles.isEmpty)

            Toggle("自动跳过缺失或无原图的画廊", isOn: $automaticallySkipsInvalid)
                .disabled(configurationIsLocked)
        }
    }

    private func progressSection(_ snapshot: StorageMigrationSnapshot) -> some View {
        Section("进度") {
            ProgressView(value: snapshot.fractionCompleted)
            LabeledContent(
                "画廊",
                value: "\(snapshot.processedGalleryCount) / \(snapshot.galleries.count)"
            )
            LabeledContent(
                "已完成 / 跳过",
                value: "\(snapshot.completedGalleryCount) / \(snapshot.skippedGalleryCount)"
            )
            if snapshot.totalFileCount > 0 {
                LabeledContent(
                    "文件",
                    value: "\(snapshot.copiedFileCount) / \(snapshot.totalFileCount)"
                )
            }
            if snapshot.totalByteCount > 0 {
                LabeledContent(
                    "数据",
                    value: "\(ByteCountFormatter.string(fromByteCount: snapshot.copiedByteCount, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: snapshot.totalByteCount, countStyle: .file))"
                )
            }
            Label(taskStateTitle(snapshot.state), systemImage: taskStateIcon(snapshot.state))
                .foregroundStyle(taskStateColor(snapshot.state))
            if let message = snapshot.errorMessage, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(snapshot.state == .failed ? .red : .secondary)
            }
        }
    }

    private func gallerySection(_ snapshot: StorageMigrationSnapshot) -> some View {
        Section("逐画廊状态") {
            ForEach(snapshot.galleries) { gallery in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: galleryStateIcon(gallery.state))
                        .foregroundStyle(galleryStateColor(gallery.state))
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("GID \(gallery.gid)")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                        Text(gallery.directoryName)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        if gallery.totalFiles > 0 {
                            Text("\(gallery.copiedFiles) / \(gallery.totalFiles) 个文件"
                                 + (gallery.currentFile.map { " · \($0)" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let message = gallery.message, !message.isEmpty {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(gallery.state == .skipped ? .orange : .secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private var controlSection: some View {
        Section("操作") {
            switch viewModel.snapshot?.state {
            case .running:
                Button("暂停", systemImage: "pause.circle") {
                    Task { await viewModel.pause() }
                }
                Button("取消任务", systemImage: "xmark.circle", role: .destructive) {
                    showsCancelConfirmation = true
                }
            case .paused:
                Button("继续", systemImage: "play.circle") {
                    Task { await viewModel.resume() }
                }
                Button("取消任务", systemImage: "xmark.circle", role: .destructive) {
                    showsCancelConfirmation = true
                }
            case .failed:
                Button("重试当前画廊", systemImage: "arrow.clockwise.circle") {
                    Task { await viewModel.resume() }
                }
                Button("跳过异常画廊并继续", systemImage: "forward.end.circle") {
                    Task { await viewModel.skip() }
                }
                Button("取消任务", systemImage: "xmark.circle", role: .destructive) {
                    showsCancelConfirmation = true
                }
            case .completed, .cancelled, nil:
                Button("建立迁移任务", systemImage: "arrow.left.arrow.right.circle") {
                    showsStartConfirmation = true
                }
                .disabled(selectedProfileID.isEmpty || profiles.isEmpty)
            }
        }
        .disabled(viewModel.isPerformingAction)
    }

    private var safetySection: some View {
        Section("恢复与安全") {
            Label("进度写入 Application Support；应用退出后任务恢复为暂停，可从当前画廊继续。", systemImage: "externaldrive.badge.timemachine")
            Label("目标文件先写临时文件并校验大小，绑定切换成功后才清理源原图；重复运行不会重复破坏数据。", systemImage: "checkmark.shield")
            Label("迁移只移动原图；缩略图、标签和阅读元数据继续保留在本机。", systemImage: "square.stack.3d.up")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var configurationIsLocked: Bool {
        guard let state = viewModel.snapshot?.state else { return false }
        return state == .running || state == .paused || state == .failed
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.error != nil },
            set: { if !$0 { viewModel.clearError() } }
        )
    }

    private func taskStateTitle(_ state: StorageMigrationTaskState) -> String {
        switch state {
        case .running: "正在迁移"
        case .paused: "已暂停，可继续"
        case .failed: "遇到异常"
        case .completed: "迁移完成"
        case .cancelled: "任务已取消"
        }
    }

    private func taskStateIcon(_ state: StorageMigrationTaskState) -> String {
        switch state {
        case .running: "arrow.left.arrow.right.circle.fill"
        case .paused: "pause.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "xmark.circle.fill"
        }
    }

    private func taskStateColor(_ state: StorageMigrationTaskState) -> Color {
        switch state {
        case .running: .accentColor
        case .paused: .orange
        case .failed: .red
        case .completed: .green
        case .cancelled: .secondary
        }
    }

    private func galleryStateIcon(_ state: StorageMigrationGalleryState) -> String {
        switch state {
        case .pending: "circle"
        case .copying: "arrow.left.arrow.right.circle"
        case .readyToSwitch: "link.circle"
        case .cleanup: "trash.circle"
        case .completed: "checkmark.circle.fill"
        case .skipped: "forward.end.circle.fill"
        }
    }

    private func galleryStateColor(_ state: StorageMigrationGalleryState) -> Color {
        switch state {
        case .pending: .secondary
        case .copying, .readyToSwitch, .cleanup: .accentColor
        case .completed: .green
        case .skipped: .orange
        }
    }
}
