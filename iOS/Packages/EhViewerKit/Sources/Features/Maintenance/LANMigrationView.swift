import Domain
import SwiftUI

public struct LANMigrationView: View {
    private let controller: any LANMigrationControlling

    @State private var role: LANMigrationRole = .receiver
    @State private var selectedComponents = Set(LANMigrationComponent.allCases)
    @State private var snapshot = LANMigrationSnapshot()
    @State private var peers: [LANMigrationPeer] = []
    @State private var manualHost = ""
    @State private var errorMessage: String?

    public init(controller: any LANMigrationControlling) {
        self.controller = controller
    }

    public var body: some View {
        Form {
            Section("迁移方向") {
                Picker("本机角色", selection: $role) {
                    Text("接收数据").tag(LANMigrationRole.receiver)
                    Text("发送数据").tag(LANMigrationRole.sender)
                }
                .pickerStyle(.segmented)

                Text(role == .sender
                    ? "本机会在同一 Wi-Fi 中广播，并在端口 54321 兼容旧版 Android 连接。"
                    : "优先自动发现新版本设备；连接旧版 Android 时也可输入它显示的 IP 地址。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("迁移内容") {
                ForEach(LANMigrationComponent.allCases) { component in
                    Toggle(component.title, isOn: componentBinding(component))
                }
                Label("登录 Cookie、Keychain 密码和其他凭据不会迁移。", systemImage: "lock.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if role == .receiver, !peers.isEmpty {
                Section("发现的设备") {
                    ForEach(peers) { peer in
                        Button {
                            run { try await controller.connect(to: peer.id) }
                        } label: {
                            HStack {
                                Label(peer.name, systemImage: "iphone.radiowaves.left.and.right")
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .disabled(!canConnect)
                    }
                }
            }

            if role == .receiver {
                Section("连接旧设备") {
                    TextField("旧设备显示的 IP 地址", text: $manualHost)
                    Button("连接 54321 端口") {
                        run { try await controller.connect(host: manualHost, port: 54_321) }
                    }
                    .disabled(manualHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !canConnect)
                }
            }

            Section("状态") {
                LabeledContent("阶段", value: stateTitle(snapshot.state))
                if let peerName = snapshot.peerName {
                    LabeledContent("设备", value: peerName)
                }
                if let version = snapshot.protocolVersion {
                    LabeledContent("协议", value: "v\(version)（EHBF v1 帧）")
                }
                if snapshot.totalFiles > 0 {
                    ProgressView(value: snapshot.fractionCompleted) {
                        Text("\(snapshot.completedFiles) / \(snapshot.totalFiles) 个文件")
                    } currentValueLabel: {
                        Text(snapshot.fractionCompleted, format: .percent.precision(.fractionLength(0)))
                    }
                }
                if let currentFile = snapshot.currentFile {
                    Text(currentFile)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                }
                if let message = snapshot.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(snapshot.state == .failed ? .red : .secondary)
                }
                if snapshot.requiresRestart {
                    Label(
                        "数据已完整接收。完全退出并重新打开 EhViewer 后，会在数据库启动前完成导入。",
                        systemImage: "arrow.clockwise.circle"
                    )
                    .foregroundStyle(.orange)
                }
            }

            Section {
                if canStart {
                    Button(role == .sender ? "准备并开始发送" : "开始接收") {
                        let components = selectedComponents.sorted { $0.rawValue < $1.rawValue }
                        run {
                            if role == .sender {
                                try await controller.startSending(components: components)
                            } else {
                                try await controller.startReceiving(components: components)
                            }
                        }
                    }
                    .disabled(selectedComponents.isEmpty)
                }
                if snapshot.state == .paused || snapshot.state == .failed {
                    Button("从断点继续") { run { try await controller.resume() } }
                }
                if isActive {
                    Button("暂停") { Task { await controller.pause() } }
                }
                if snapshot.state != .idle && snapshot.state != .cancelled {
                    Button("取消并清理临时数据", role: .destructive) {
                        Task { await controller.cancel() }
                    }
                }
            }
        }
        .navigationTitle("Wi-Fi 数据迁移")
        .task { await observe() }
        .alert("无法继续迁移", isPresented: errorBinding) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "请检查网络和迁移状态后重试。")
        }
    }

    private var canStart: Bool {
        [.idle, .completed, .cancelled].contains(snapshot.state) && !snapshot.requiresRestart
    }

    private var canConnect: Bool {
        snapshot.role == .receiver && snapshot.state == .discovering
    }

    private var isActive: Bool {
        [.preparing, .advertising, .discovering, .connecting, .negotiating, .transferring]
            .contains(snapshot.state)
    }

    private func componentBinding(_ component: LANMigrationComponent) -> Binding<Bool> {
        Binding(
            get: { selectedComponents.contains(component) },
            set: { enabled in
                if enabled { selectedComponents.insert(component) }
                else { selectedComponents.remove(component) }
            }
        )
    }

    private func observe() async {
        snapshot = await controller.snapshot()
        peers = await controller.discoveredPeers()
        let stream = await controller.updates()
        for await value in stream {
            guard !Task.isCancelled else { return }
            snapshot = value
            peers = await controller.discoveredPeers()
            if let role = value.role { self.role = role }
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await operation() }
            catch { errorMessage = String(describing: error) }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func stateTitle(_ state: LANMigrationState) -> String {
        switch state {
        case .idle: "未开始"
        case .preparing: "准备快照"
        case .advertising: "等待连接"
        case .discovering: "发现设备"
        case .connecting: "连接中"
        case .negotiating: "版本握手"
        case .transferring: "传输中"
        case .paused: "已暂停"
        case .failed: "失败"
        case .completed: "已完成"
        case .cancelled: "已取消"
        }
    }
}
