import Domain
import SwiftUI

@MainActor
private final class GalleryArchiveViewModel: ObservableObject {
    @Published private(set) var snapshot: LocalGalleryArchiveSnapshot?
    @Published private(set) var isPerformingAction = false
    @Published private(set) var error: AppError?

    private let controller: any LocalGalleryArchiveControlling

    init(controller: any LocalGalleryArchiveControlling) {
        self.controller = controller
    }

    func restore() async { snapshot = await controller.snapshot() }

    func observe() async {
        for await value in await controller.updates() {
            if Task.isCancelled { return }
            snapshot = value
        }
    }

    func start() async { await perform { try await controller.start() } }
    func pause() async { await performNonthrowing { await controller.pause() } }
    func resume() async { await perform { try await controller.resume() } }
    func cancel() async { await performNonthrowing { await controller.cancel() } }
    func skip() async { await perform { try await controller.skipFailedGallery() } }
    func clearError() { error = nil }

    private func perform(_ operation: () async throws -> Void) async {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        error = nil
        defer { isPerformingAction = false }
        do { try await operation() }
        catch let value as AppError { error = value }
        catch is CancellationError { error = .cancelled }
        catch { self.error = .file(.notReadable) }
    }

    private func performNonthrowing(_ operation: () async -> Void) async {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        error = nil
        await operation()
        isPerformingAction = false
    }
}

/// Files-visible, one-ZIP-per-gallery archive queue for completed local downloads.
public struct GalleryArchiveView: View {
    @StateObject private var viewModel: GalleryArchiveViewModel
    @State private var showsStartConfirmation = false
    @State private var showsCancelConfirmation = false

    public init(controller: any LocalGalleryArchiveControlling) {
        _viewModel = StateObject(wrappedValue: GalleryArchiveViewModel(controller: controller))
    }

    public var body: some View {
        Form {
            destinationSection
            if let snapshot = viewModel.snapshot {
                progressSection(snapshot)
                gallerySection(snapshot)
            }
            controlSection
            safetySection
        }
        .navigationTitle("逐画廊 ZIP 归档")
        .task {
            await viewModel.restore()
            await viewModel.observe()
        }
        .confirmationDialog(
            "建立 ZIP 归档队列？",
            isPresented: $showsStartConfirmation,
            titleVisibility: .visible
        ) {
            Button("开始归档") { Task { await viewModel.start() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有原图存储在本机的已完成画廊都会各自生成一个 ZIP；已有同名 ZIP 仅在新文件完整写入后替换。")
        }
        .confirmationDialog(
            "取消归档任务？",
            isPresented: $showsCancelConfirmation,
            titleVisibility: .visible
        ) {
            Button("取消任务", role: .destructive) {
                Task { await viewModel.cancel() }
            }
            Button("继续归档", role: .cancel) {}
        } message: {
            Text("已完成的 ZIP 会保留；当前未完成的临时文件会被清理。之后可重新建立任务。")
        }
        .alert("归档操作失败", isPresented: errorBinding) {
            Button("好", role: .cancel) { viewModel.clearError() }
        } message: {
            Text(errorMessage)
        }
    }

    private var destinationSection: some View {
        Section("归档位置") {
            Label("Files → 我的 iPhone → EhViewer Downloads → Gallery Archives", systemImage: "folder.badge.gearshape")
                .font(.footnote)
            Text("ZIP 是可导出的交换副本；原下载和阅读进度不会被修改。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func progressSection(_ snapshot: LocalGalleryArchiveSnapshot) -> some View {
        Section("队列进度") {
            ProgressView(value: snapshot.fractionCompleted)
            LabeledContent(
                "画廊",
                value: "\(snapshot.processedGalleryCount) / \(snapshot.galleries.count)"
            )
            LabeledContent(
                "完成 / 跳过",
                value: "\(snapshot.completedGalleryCount) / \(snapshot.skippedGalleryCount)"
            )
            if snapshot.totalFileCount > 0 {
                LabeledContent(
                    "文件",
                    value: "\(snapshot.archivedFileCount) / \(snapshot.totalFileCount)"
                )
            }
            if snapshot.totalByteCount > 0 {
                LabeledContent(
                    "已写入",
                    value: ByteCountFormatter.string(
                        fromByteCount: snapshot.archivedByteCount,
                        countStyle: .file
                    )
                )
            }
            if let available = snapshot.availableCapacity {
                LabeledContent(
                    "目标剩余空间",
                    value: ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
                )
            }
            if let required = snapshot.requiredCapacity,
               snapshot.state == .running || snapshot.state == .failed {
                LabeledContent(
                    "当前所需空间",
                    value: ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
                )
            }
            Label(stateTitle(snapshot.state), systemImage: stateIcon(snapshot.state))
                .foregroundStyle(stateColor(snapshot.state))
            if let message = snapshot.errorMessage, !message.isEmpty {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(snapshot.state == .failed ? .red : .secondary)
            }
        }
    }

    private func gallerySection(_ snapshot: LocalGalleryArchiveSnapshot) -> some View {
        Section("逐画廊任务") {
            ForEach(snapshot.galleries) { gallery in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: galleryIcon(gallery.state))
                        .foregroundStyle(galleryColor(gallery.state))
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(gallery.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Text("GID \(gallery.gid) · \(gallery.archiveFileName)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if gallery.totalFiles > 0 {
                            Text("\(gallery.archivedFiles) / \(gallery.totalFiles) 个文件"
                                 + (gallery.currentFile.map { " · \($0)" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let message = gallery.errorMessage, !message.isEmpty {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(gallery.state == .failed ? .red : .orange)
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
                Button("跳过并继续", systemImage: "forward.end.circle") {
                    Task { await viewModel.skip() }
                }
                Button("取消任务", systemImage: "xmark.circle", role: .destructive) {
                    showsCancelConfirmation = true
                }
            case .completed, .cancelled, nil:
                Button("建立归档队列", systemImage: "doc.zipper") {
                    showsStartConfirmation = true
                }
            }
        }
        .disabled(viewModel.isPerformingAction)
    }

    private var safetySection: some View {
        Section("恢复与安全") {
            Label("每个画廊先写隐藏的临时 ZIP，完成并校验目录后再替换正式文件。", systemImage: "checkmark.shield")
            Label("暂停、失败或应用退出后只重建当前 ZIP；已完成画廊不会重复处理。", systemImage: "arrow.clockwise.icloud")
            Label("开始队列和每个画廊写入前都会检查剩余空间，并额外保留 32 MB 安全余量。", systemImage: "internaldrive")
            Label("JPEG、PNG、WebP 等原图使用无二次压缩的流式 ZIP，避免一次载入整本画廊。", systemImage: "memorychip")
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

    private var errorMessage: String {
        guard let error = viewModel.error else { return "请稍后重试。" }
        return switch error {
        case .storageFull: "剩余空间不足，请先清理 Files 所在存储空间。"
        case .file(.notFound): "没有原图存储在本机的已完成画廊。"
        case .file(.conflict): "已有归档任务尚未结束，请继续或取消当前任务。"
        case .file(.notReadable): "无法读取本地原图或剩余空间信息。"
        case .file(.notWritable): "无法写入 Gallery Archives 文件夹。"
        default: ErrorPresenter.presentation(for: error).message
        }
    }

    private func stateTitle(_ state: LocalGalleryArchiveTaskState) -> String {
        switch state {
        case .running: "正在归档"
        case .paused: "已暂停，可继续"
        case .failed: "当前画廊失败"
        case .completed: "归档完成"
        case .cancelled: "任务已取消"
        }
    }

    private func stateIcon(_ state: LocalGalleryArchiveTaskState) -> String {
        switch state {
        case .running: "doc.zipper"
        case .paused: "pause.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "xmark.circle.fill"
        }
    }

    private func stateColor(_ state: LocalGalleryArchiveTaskState) -> Color {
        switch state {
        case .running: .accentColor
        case .paused: .orange
        case .failed: .red
        case .completed: .green
        case .cancelled: .secondary
        }
    }

    private func galleryIcon(_ state: LocalGalleryArchiveGalleryState) -> String {
        switch state {
        case .pending: "circle"
        case .archiving: "doc.zipper"
        case .failed: "exclamationmark.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .skipped: "forward.end.circle.fill"
        }
    }

    private func galleryColor(_ state: LocalGalleryArchiveGalleryState) -> Color {
        switch state {
        case .pending: .secondary
        case .archiving: .accentColor
        case .failed: .red
        case .completed: .green
        case .skipped: .orange
        }
    }
}
