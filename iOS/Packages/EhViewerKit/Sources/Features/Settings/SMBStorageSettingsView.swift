import Domain
import SwiftUI

public struct SMBStorageSettingsView: View {
    private struct EditorTarget: Identifiable {
        var profile: SMBStorageProfile
        var isNew: Bool
        var id: String { profile.id }
    }

    private let storage: any SMBStorageManaging
    private let migration: (any StorageMigrationControlling)?
    private let integrity: (any NASIntegrityControlling)?
    private let deletionQueue: (any NASDeletionQueueing)?
    @State private var profiles: [SMBStorageProfile] = []
    @State private var selection: DownloadOriginalsStorageSelection = .local
    @State private var editor: EditorTarget?
    @State private var busyProfileID: String?
    @State private var message: String?
    @State private var isError = false

    public init(
        storage: any SMBStorageManaging,
        migration: (any StorageMigrationControlling)? = nil,
        integrity: (any NASIntegrityControlling)? = nil,
        deletionQueue: (any NASDeletionQueueing)? = nil
    ) {
        self.storage = storage
        self.migration = migration
        self.integrity = integrity
        self.deletionQueue = deletionQueue
    }

    public var body: some View {
        List {
            Section("新下载的原图") {
                Button {
                    Task { await selectLocal() }
                } label: {
                    storageRow(
                        title: "本机存储",
                        subtitle: "原图、缩略图和元数据都保存在本机",
                        selected: selection == .local,
                        systemImage: "iphone"
                    )
                }
                .buttonStyle(.plain)

                ForEach(profiles) { profile in
                    Button {
                        Task { await select(profile) }
                    } label: {
                        storageRow(
                            title: profile.name,
                            subtitle: profile.displayAddress,
                            selected: isSelected(profile),
                            systemImage: "externaldrive.connected.to.line.below"
                        )
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除", role: .destructive) {
                            Task { await remove(profile) }
                        }
                        Button("编辑") {
                            editor = EditorTarget(profile: profile, isNew: false)
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button("测试连接", systemImage: "bolt.horizontal.circle") {
                            Task { await test(profile) }
                        }
                        Button("编辑", systemImage: "pencil") {
                            editor = EditorTarget(profile: profile, isNew: false)
                        }
                        Button("删除", systemImage: "trash", role: .destructive) {
                            Task { await remove(profile) }
                        }
                    }
                }
            }

            Section("工作方式") {
                Label(
                    "下载先写入本机持久暂存区；所有页面完成后，再整体提交到 NAS。应用中断后会从提交日志继续。",
                    systemImage: "arrow.triangle.2.circlepath"
                )
                Label(
                    "只有原图放在 SMB；缩略图、标签和阅读元数据仍留在本机，远程原图会按需缓存。",
                    systemImage: "square.stack.3d.up"
                )
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            if migration != nil || integrity != nil || deletionQueue != nil {
                Section("维护") {
                    if let migration {
                        NavigationLink {
                            StorageMigrationView(storage: storage, migration: migration)
                        } label: {
                            Label("本地与 NAS 双向迁移", systemImage: "arrow.left.arrow.right")
                        }
                    }
                    if let integrity {
                        NavigationLink {
                            NASIntegrityView(storage: storage, integrity: integrity)
                        } label: {
                            Label("NAS 完整性检测与修复", systemImage: "checkmark.shield")
                        }
                    }
                    if let deletionQueue {
                        NavigationLink {
                            NASDeletionQueueView(queue: deletionQueue)
                        } label: {
                            Label("NAS 删除队列", systemImage: "trash.slash")
                        }
                    }
                }
            }
        }
        .navigationTitle("SMB / NAS")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("添加", systemImage: "plus") {
                    editor = EditorTarget(profile: SMBStorageProfile(), isNew: true)
                }
            }
        }
        .overlay {
            if busyProfileID == "loading" {
                ProgressView("正在读取配置…")
            }
        }
        .task { await reload() }
        .sheet(item: $editor) { target in
            NavigationStack {
                SMBProfileEditorView(
                    storage: storage,
                    profile: target.profile,
                    isNew: target.isNew
                ) { saved in
                    editor = nil
                    Task {
                        await reload()
                        await select(saved)
                    }
                }
            }
        }
        .alert(isError ? "SMB 操作失败" : "SMB", isPresented: messageBinding) {
            Button("好", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    @ViewBuilder
    private func storageRow(
        title: String,
        subtitle: String,
        selected: Bool,
        systemImage: String
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .frame(width: 24)
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if busyProfileID == title {
                ProgressView()
            } else if selected {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
            }
        }
        .contentShape(Rectangle())
    }

    private var messageBinding: Binding<Bool> {
        Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )
    }

    private func isSelected(_ profile: SMBStorageProfile) -> Bool {
        selection == .smb(profileID: profile.id)
    }

    @MainActor
    private func reload() async {
        if profiles.isEmpty { busyProfileID = "loading" }
        profiles = await storage.smbProfiles()
        selection = await storage.selectedDownloadStorage()
        busyProfileID = nil
    }

    @MainActor
    private func selectLocal() async {
        await storage.selectLocalDownloadStorage()
        selection = .local
    }

    @MainActor
    private func select(_ profile: SMBStorageProfile) async {
        busyProfileID = profile.name
        defer { busyProfileID = nil }
        do {
            try await storage.selectSMBDownloadStorage(profileID: profile.id)
            selection = .smb(profileID: profile.id)
        } catch {
            show(error)
        }
    }

    @MainActor
    private func test(_ profile: SMBStorageProfile) async {
        busyProfileID = profile.name
        defer { busyProfileID = nil }
        do {
            try await storage.testSMBProfile(id: profile.id)
            isError = false
            message = "连接成功，已完成目录创建、写入、读回和清理验证。"
        } catch {
            show(error)
        }
    }

    @MainActor
    private func remove(_ profile: SMBStorageProfile) async {
        busyProfileID = profile.name
        defer { busyProfileID = nil }
        do {
            try await storage.removeSMBProfile(id: profile.id)
            await reload()
        } catch {
            show(error)
        }
    }

    @MainActor
    private func show(_ error: any Error) {
        isError = true
        message = SMBSettingsErrorText.describe(error)
    }
}

private struct SMBProfileEditorView: View {
    private let storage: any SMBStorageManaging
    private let isNew: Bool
    private let onSaved: (SMBStorageProfile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var profile: SMBStorageProfile
    @State private var password = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(
        storage: any SMBStorageManaging,
        profile: SMBStorageProfile,
        isNew: Bool,
        onSaved: @escaping (SMBStorageProfile) -> Void
    ) {
        self.storage = storage
        self.isNew = isNew
        self.onSaved = onSaved
        _profile = State(initialValue: profile)
    }

    var body: some View {
        Form {
            Section("服务器") {
                TextField("配置名称", text: $profile.name)
                TextField("主机名或 IP", text: $profile.host)
                    .autocorrectionDisabled()
                TextField("端口", value: $profile.port, format: .number)
                TextField("共享名称", text: $profile.share)
                    .autocorrectionDisabled()
                TextField("基础目录（可选）", text: $profile.basePath)
                    .autocorrectionDisabled()
            }

            Section("凭据") {
                TextField("用户名", text: $profile.username)
                    .autocorrectionDisabled()
                SecureField(isNew ? "密码（访客可留空）" : "密码（留空则保持不变）", text: $password)
                TextField("域（可选）", text: $profile.domain)
                    .autocorrectionDisabled()
            }

            Section("连接") {
                Stepper(value: $profile.timeoutSeconds, in: 5...300, step: 5) {
                    LabeledContent("超时", value: "\(profile.timeoutSeconds) 秒")
                }
                Toggle("要求 SMB3 加密", isOn: $profile.requiresEncryption)
                Text("启用后，如果服务器不支持 SMB3 加密，连接测试会直接失败。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Spacer()
                        if isSaving { ProgressView().padding(.trailing, 6) }
                        Text("测试并保存")
                        Spacer()
                    }
                }
                .disabled(isSaving || profile.host.trimmingCharacters(in: .whitespaces).isEmpty
                    || profile.share.trimmingCharacters(in: .whitespaces).isEmpty)
            } footer: {
                Text("保存前会用临时目录执行创建、写入、读回和删除；失败不会覆盖当前生效的配置。")
            }
        }
        .navigationTitle(isNew ? "添加 SMB" : "编辑 SMB")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .alert("无法保存 SMB 配置", isPresented: errorBinding) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    @MainActor
    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            let credential: String? = isNew || !password.isEmpty ? password : nil
            let saved = try await storage.saveAndTestSMBProfile(profile, password: credential)
            onSaved(saved)
        } catch {
            errorMessage = SMBSettingsErrorText.describe(error)
        }
    }
}

private enum SMBSettingsErrorText {
    static func describe(_ error: any Error) -> String {
        guard let error = error as? AppError else { return "连接失败，请检查服务器地址和网络。" }
        return switch error {
        case .authentication: "凭据不可用，请检查用户名、密码和域。"
        case .permission(.localNetwork): "请在系统设置中允许 EhViewer 访问局域网。"
        case .permission(.keychain): "无法安全保存密码，请检查 Keychain 权限。"
        case .permission: "服务器拒绝了目录或文件操作。"
        case .network(.offline): "当前无法访问该局域网服务器。"
        case .network(.timeout): "连接超时，请检查地址、端口或延长超时时间。"
        case .network(.connectionLost): "SMB 连接已中断，请稍后重试。"
        case .file(.conflict): "目标路径中存在同名文件，无法创建目录。"
        case .file(.invalidFormat): "配置或基础目录格式无效。"
        case .file(.notWritable): "共享目录不可写。"
        case .storageFull: "NAS 可用空间不足。"
        case .cancelled: "操作已取消。"
        default: "SMB 操作失败，请检查服务器配置和共享权限。"
        }
    }
}
