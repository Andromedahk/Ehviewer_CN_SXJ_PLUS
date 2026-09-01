import Domain
import Foundation
#if canImport(Network)
import Network
#endif

/// Durable, idempotent queue for moving deleted SMB galleries into the user-managed `DEL`
/// directory. Queue persistence always precedes remote or local destructive work.
public actor NASDeletionQueue: NASDeletionQueueing {
    private struct Envelope: Codable, Sendable {
        static let currentVersion = 1

        var version = currentVersion
        var tasks: [NASDeletionTask]
        var updatedAt: Date
    }

    private let smbStorage: SMBStorageService
    private let stateRoot: URL
    private let stateURL: URL
    private let fileManager: FileManager
    private let scheduleBackgroundWork: @Sendable () -> Void
    private let monitorsNetworkChanges: Bool
    private var tasks: [NASDeletionTask] = []
    private var updatedAt = Date()
    private var didRestore = false
    private var isProcessing = false
    private var worker: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<NASDeletionQueueSnapshot>.Continuation] = [:]
    #if canImport(Network)
    private var networkMonitor: NWPathMonitor?
    private let networkMonitorQueue = DispatchQueue(label: "org.ehviewer.ios.nas-deletion-network")
    #endif

    public init(
        smbStorage: SMBStorageService,
        stateRoot: URL,
        fileManager: FileManager = .default,
        monitorsNetworkChanges: Bool = true,
        scheduleBackgroundWork: @escaping @Sendable () -> Void = {}
    ) {
        self.smbStorage = smbStorage
        self.stateRoot = stateRoot.standardizedFileURL
        stateURL = stateRoot.standardizedFileURL
            .appendingPathComponent("queue-v1.json", isDirectory: false)
        self.fileManager = fileManager
        self.monitorsNetworkChanges = monitorsNetworkChanges
        self.scheduleBackgroundWork = scheduleBackgroundWork
    }

    public func restoreAfterLaunch() async {
        do {
            try restoreIfNeeded()
            startNetworkMonitoringIfNeeded()
            if !tasks.isEmpty { scheduleBackgroundWork() }
        } catch {
            // A corrupt queue must not be replaced implicitly. enqueue/retry will continue to
            // surface the persistence failure until the state is repaired explicitly.
        }
    }

    public func snapshot() async -> NASDeletionQueueSnapshot {
        try? restoreIfNeeded()
        return makeSnapshot()
    }

    public func updates() async -> AsyncStream<NASDeletionQueueSnapshot> {
        try? restoreIfNeeded()
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<NASDeletionQueueSnapshot>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(makeSnapshot())
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    public func enqueue(_ requests: [NASDeletionRequest]) async throws {
        try restoreIfNeeded()
        guard !requests.isEmpty else { return }
        let now = Date()
        var normalized: [(request: NASDeletionRequest, directory: String)] = []
        normalized.reserveCapacity(requests.count)
        for request in requests {
            let profileID = request.profileID.trimmingCharacters(in: .whitespacesAndNewlines)
            let directory = try validatedDirectoryName(request.directoryName)
            guard request.galleryID >= 0, !profileID.isEmpty,
                  directory.caseInsensitiveCompare("DEL") != .orderedSame else {
                throw AppError.file(.invalidFormat)
            }
            var value = request
            value.profileID = profileID
            normalized.append((value, directory))
        }

        for value in normalized {
            if let index = tasks.firstIndex(where: {
                $0.profileID == value.request.profileID && $0.directoryName == value.directory
            }) {
                tasks[index].galleryID = value.request.galleryID
                tasks[index].title = value.request.title
                tasks[index].attempts = 0
                tasks[index].lastAttemptAt = nil
                tasks[index].nextAttemptAt = nil
                tasks[index].lastError = nil
            } else {
                tasks.append(NASDeletionTask(
                    galleryID: value.request.galleryID,
                    title: value.request.title,
                    profileID: value.request.profileID,
                    directoryName: value.directory,
                    createdAt: now
                ))
            }
        }
        updatedAt = now
        sortTasks()
        try persist()
        publish()
        scheduleBackgroundWork()
        Task { [weak self] in await self?.retryNow() }
    }

    public func retryNow() async {
        guard (try? restoreIfNeeded()) != nil else { return }
        await drain(force: true)
    }

    public func performBackgroundMaintenance() async -> Bool {
        guard (try? restoreIfNeeded()) != nil else { return false }
        await drain(force: false)
        return tasks.isEmpty
    }

    public func suspend() async {
        let active = worker
        active?.cancel()
        await active?.value
    }

    private func drain(force: Bool) async {
        if let active = worker {
            await active.value
            return
        }
        guard tasks.contains(where: { force || isEligible($0, at: Date()) }) else {
            if !tasks.isEmpty { scheduleBackgroundWork() }
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDrain(force: force)
        }
        worker = task
        await task.value
    }

    private func runDrain(force: Bool) async {
        isProcessing = true
        publish()
        defer {
            isProcessing = false
            worker = nil
            publish()
            if !tasks.isEmpty { scheduleBackgroundWork() }
        }

        var attempted: Set<UUID> = []
        while attempted.count < 256 {
            do { try Task.checkCancellation() } catch { return }
            let now = Date()
            guard let task = tasks.first(where: {
                !attempted.contains($0.id) && (force || isEligible($0, at: now))
            }) else { return }
            attempted.insert(task.id)
            let previousTasks = tasks
            let previousUpdatedAt = updatedAt
            do {
                try await smbStorage.performQueuedDeletion(task)
                guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { continue }
                tasks.remove(at: index)
            } catch is CancellationError {
                return
            } catch let error as AppError where error == .cancelled {
                return
            } catch {
                guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { continue }
                let attemptDate = Date()
                tasks[index].attempts += 1
                tasks[index].lastAttemptAt = attemptDate
                tasks[index].nextAttemptAt = attemptDate.addingTimeInterval(
                    Self.backoff(attempts: tasks[index].attempts)
                )
                tasks[index].lastError = Self.message(for: error)
            }
            updatedAt = Date()
            do {
                try persist()
            } catch {
                // Keep the in-memory task visible, stop remote work, and avoid claiming another
                // completion that cannot be durably recorded.
                tasks = previousTasks
                updatedAt = previousUpdatedAt
                return
            }
            publish()
        }
    }

    private func restoreIfNeeded() throws {
        guard !didRestore else { return }
        try ensureStateRoot()
        guard fileManager.fileExists(atPath: stateURL.path) else {
            didRestore = true
            return
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let envelope = try decoder.decode(Envelope.self, from: Data(contentsOf: stateURL))
            guard envelope.version == Envelope.currentVersion else {
                throw AppError.file(.invalidFormat)
            }
            var keys: Set<String> = []
            for task in envelope.tasks {
                let directory = try validatedDirectoryName(task.directoryName)
                guard task.galleryID >= 0, !task.profileID.isEmpty,
                      directory.caseInsensitiveCompare("DEL") != .orderedSame,
                      keys.insert("\(task.profileID)\u{0}\(directory)").inserted else {
                    throw AppError.file(.corrupt)
                }
            }
            tasks = envelope.tasks
            updatedAt = envelope.updatedAt
            sortTasks()
            didRestore = true
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.corrupt)
        }
    }

    private func persist() throws {
        try ensureStateRoot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        do {
            try encoder.encode(Envelope(tasks: tasks, updatedAt: updatedAt))
                .write(to: stateURL, options: [.atomic])
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func ensureStateRoot() throws {
        do {
            try fileManager.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func validatedDirectoryName(_ value: String) throws -> String {
        let normalized = try SMBPath.validated(value, allowsEmpty: false)
        guard !normalized.contains("/") else { throw AppError.file(.invalidFormat) }
        return normalized
    }

    private func makeSnapshot() -> NASDeletionQueueSnapshot {
        NASDeletionQueueSnapshot(
            tasks: tasks,
            isProcessing: isProcessing,
            updatedAt: updatedAt
        )
    }

    private func sortTasks() {
        tasks.sort {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private func isEligible(_ task: NASDeletionTask, at date: Date) -> Bool {
        task.nextAttemptAt.map { $0 <= date } ?? true
    }

    private func publish() {
        let snapshot = makeSnapshot()
        for observer in observers.values { observer.yield(snapshot) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers.removeValue(forKey: identifier)
    }

    private func startNetworkMonitoringIfNeeded() {
        #if canImport(Network)
        guard monitorsNetworkChanges, networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { await self?.retryNow() }
        }
        networkMonitor = monitor
        monitor.start(queue: networkMonitorQueue)
        #endif
    }

    private static func backoff(attempts: Int) -> TimeInterval {
        let exponent = min(max(0, attempts - 1), 10)
        return min(6 * 60 * 60, 30 * pow(2, Double(exponent)))
    }

    private static func message(for error: any Error) -> String {
        guard let error = error as? AppError else { return "NAS 删除任务执行失败" }
        return switch error {
        case .authentication: "SMB 身份验证失败"
        case .network(.offline): "NAS 当前离线"
        case .network(.timeout): "NAS 响应超时"
        case .network(.connectionLost): "NAS 连接已中断"
        case .permission: "没有修改 NAS 目录的权限"
        case .file(.notFound): "NAS 配置不存在"
        case .file(.notWritable): "无法保存删除队列或移动 NAS 目录"
        case .storageFull: "本机或 NAS 空间不足"
        default: "NAS 删除任务执行失败"
        }
    }
}
