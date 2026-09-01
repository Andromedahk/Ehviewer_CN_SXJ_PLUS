import Domain
import SwiftUI

@MainActor
private final class NASDeletionQueueViewModel: ObservableObject {
    @Published private(set) var snapshot = NASDeletionQueueSnapshot()

    private let queue: any NASDeletionQueueing

    init(queue: any NASDeletionQueueing) {
        self.queue = queue
    }

    func start() async {
        snapshot = await queue.snapshot()
        for await value in await queue.updates() {
            if Task.isCancelled { return }
            snapshot = value
        }
    }

    func retryNow() async { await queue.retryNow() }
}

public struct NASDeletionQueueView: View {
    @StateObject private var viewModel: NASDeletionQueueViewModel

    public init(queue: any NASDeletionQueueing) {
        _viewModel = StateObject(wrappedValue: NASDeletionQueueViewModel(queue: queue))
    }

    public var body: some View {
        List {
            Section("队列状态") {
                LabeledContent("等待移入 DEL", value: String(viewModel.snapshot.pendingCount))
                if viewModel.snapshot.isProcessing {
                    HStack {
                        ProgressView()
                        Text("正在连接 NAS 并处理…")
                    }
                }
                Button("立即重试", systemImage: "arrow.clockwise") {
                    Task { await viewModel.retryNow() }
                }
                .disabled(viewModel.snapshot.tasks.isEmpty || viewModel.snapshot.isProcessing)
            }

            if viewModel.snapshot.tasks.isEmpty {
                ContentUnavailableView(
                    "没有待处理任务",
                    systemImage: "checkmark.circle",
                    description: Text("NAS 删除队列为空。")
                )
            } else {
                Section("待处理目录") {
                    ForEach(viewModel.snapshot.tasks) { task in
                        VStack(alignment: .leading, spacing: 6) {
                            if let title = task.title, !title.isEmpty {
                                Text(title).font(.headline).lineLimit(2)
                            } else {
                                Text("GID \(task.galleryID)").font(.headline)
                            }
                            Text("\(task.profileID) / \(task.directoryName)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            if task.attempts > 0 {
                                Text("已尝试 \(task.attempts) 次")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            if let error = task.lastError, !error.isEmpty {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            Section("工作方式") {
                Text("删除下载时会先持久化任务，再清理本地记录。NAS 在线时目录会移动到共享根目录的 DEL；源目录已经不存在时按成功处理。")
                Text("NAS 离线、连接中断或应用退出不会丢失任务；网络恢复、系统后台调度或下次启动后会继续执行。")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .navigationTitle("NAS 删除队列")
        .task { await viewModel.start() }
    }
}
