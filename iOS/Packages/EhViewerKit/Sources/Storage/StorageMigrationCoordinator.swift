import Domain
import Foundation

/// Foreground SMB migration state machine. Every gallery crosses copy, binding switch and source
/// cleanup checkpoints independently, so interruption never makes the whole library ambiguous.
public actor StorageMigrationCoordinator: StorageMigrationControlling {
    private struct Envelope: Codable, Sendable {
        static let currentVersion = 1

        var version = currentVersion
        var snapshot: StorageMigrationSnapshot
    }

    private struct SkippableGalleryError: Error, Sendable {
        var message: String
    }

    private let repository: any DownloadMaintenanceRepository
    private let synchronizer: any DownloadStorageMigrationSynchronizing
    private let smbStorage: SMBStorageService
    private let localDownloadRoot: URL
    private let stateRoot: URL
    private let stateURL: URL
    private let fileManager: FileManager
    private var storedSnapshot: StorageMigrationSnapshot?
    private var didRestore = false
    private var worker: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<StorageMigrationSnapshot?>.Continuation] = [:]

    public init(
        repository: any DownloadMaintenanceRepository,
        synchronizer: any DownloadStorageMigrationSynchronizing,
        smbStorage: SMBStorageService,
        localDownloadRoot: URL,
        stateRoot: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.repository = repository
        self.synchronizer = synchronizer
        self.smbStorage = smbStorage
        self.localDownloadRoot = localDownloadRoot.standardizedFileURL
        let root = stateRoot?.standardizedFileURL
            ?? localDownloadRoot.standardizedFileURL
                .appendingPathComponent(".StorageMigration", isDirectory: true)
        self.stateRoot = root
        stateURL = root.appendingPathComponent("task-v1.json", isDirectory: false)
        self.fileManager = fileManager
    }

    public func restoreAfterLaunch() async {
        do {
            try restoreIfNeeded()
        } catch {
            storedSnapshot = nil
        }
    }

    public func snapshot() async -> StorageMigrationSnapshot? {
        try? restoreIfNeeded()
        return storedSnapshot
    }

    public func updates() async -> AsyncStream<StorageMigrationSnapshot?> {
        try? restoreIfNeeded()
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<StorageMigrationSnapshot?>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(storedSnapshot)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    public func start(_ request: StorageMigrationRequest) async throws {
        try restoreIfNeeded()
        if let state = storedSnapshot?.state, state == .running || state == .paused {
            throw AppError.file(.conflict)
        }
        let profileID = request.smbProfileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !profileID.isEmpty,
              await smbStorage.smbProfiles().contains(where: { $0.id == profileID }) else {
            throw AppError.file(.notFound)
        }
        var normalizedRequest = request
        normalizedRequest.smbProfileID = profileID
        await synchronizer.prepareForStorageMigration()

        let downloads = try await repository.maintenanceDownloads()
        let finishedIDs = Set(downloads.lazy.filter { $0.state == .finished }.map(\.gid))
        let galleries = try await repository.maintenanceDirectoryBindings().compactMap {
            binding -> StorageMigrationGallerySnapshot? in
            guard finishedIDs.contains(binding.gid),
                  let rawName = binding.directoryName,
                  let directoryName = try? validatedDirectoryName(rawName) else { return nil }
            switch normalizedRequest.direction {
            case .localToSMB:
                guard binding.storageType != DownloadDirectoryBinding.smbStorageType else {
                    return nil
                }
            case .smbToLocal:
                guard binding.storageType == DownloadDirectoryBinding.smbStorageType,
                      binding.storageProfileID == profileID else { return nil }
            }
            return StorageMigrationGallerySnapshot(
                gid: binding.gid,
                directoryName: directoryName
            )
        }.sorted { $0.gid < $1.gid }

        let now = Date()
        storedSnapshot = StorageMigrationSnapshot(
            request: normalizedRequest,
            state: galleries.isEmpty ? .completed : .running,
            galleries: galleries,
            createdAt: now,
            updatedAt: now
        )
        try persist()
        publish()
        if !galleries.isEmpty { scheduleWorker() }
    }

    public func pause() async {
        guard var snapshot = storedSnapshot, snapshot.state == .running else { return }
        snapshot.state = .paused
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try? persist()
        publish()
        let active = worker
        active?.cancel()
        await active?.value
    }

    public func resume() async throws {
        try restoreIfNeeded()
        guard var snapshot = storedSnapshot,
              snapshot.state == .paused || snapshot.state == .failed else {
            throw AppError.file(.conflict)
        }
        if let active = worker {
            active.cancel()
            await active.value
        }
        await synchronizer.prepareForStorageMigration()
        snapshot.state = .running
        snapshot.errorMessage = nil
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try persist()
        publish()
        scheduleWorker()
    }

    public func cancel() async {
        guard var snapshot = storedSnapshot,
              snapshot.state != .completed,
              snapshot.state != .cancelled else { return }
        snapshot.state = .cancelled
        snapshot.errorMessage = nil
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try? persist()
        publish()
        let active = worker
        active?.cancel()
        await active?.value
        await discardCurrentPartialWork(snapshot)
    }

    public func skipFailedGallery() async throws {
        try restoreIfNeeded()
        guard var snapshot = storedSnapshot,
              snapshot.state == .failed,
              let gid = snapshot.currentGalleryID,
              let index = snapshot.galleries.firstIndex(where: { $0.gid == gid }),
              snapshot.galleries[index].state != .completed,
              snapshot.galleries[index].state != .skipped else {
            throw AppError.file(.conflict)
        }
        if let active = worker { await active.value }
        snapshot.galleries[index].state = .skipped
        snapshot.galleries[index].message = snapshot.errorMessage ?? "用户已跳过"
        snapshot.currentGalleryID = nil
        snapshot.errorMessage = nil
        snapshot.state = .running
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try persist()
        publish()
        scheduleWorker()
    }

    private func scheduleWorker() {
        guard worker == nil,
              let snapshot = storedSnapshot,
              snapshot.state == .running else { return }
        let taskID = snapshot.id
        worker = Task { [weak self] in
            await self?.run(taskID: taskID)
        }
    }

    private func run(taskID: UUID) async {
        defer { worker = nil }
        while let snapshot = storedSnapshot,
              snapshot.id == taskID,
              snapshot.state == .running {
            guard let index = snapshot.galleries.firstIndex(where: {
                $0.state != .completed && $0.state != .skipped
            }) else {
                var completed = snapshot
                completed.state = .completed
                completed.currentGalleryID = nil
                completed.errorMessage = nil
                completed.updatedAt = Date()
                storedSnapshot = completed
                try? persist()
                publish()
                return
            }
            do {
                try await migrateGallery(taskID: taskID, index: index)
            } catch is CancellationError {
                return
            } catch let error as AppError where error == .cancelled {
                // SMB maps a cancelled range read/upload into the shared typed error. Pause and
                // cancel have already persisted their authoritative state before stopping worker.
                return
            } catch let error as SkippableGalleryError {
                guard var current = storedSnapshot, current.id == taskID else { return }
                if current.request.automaticallySkipsInvalidGalleries {
                    current.galleries[index].state = .skipped
                    current.galleries[index].message = error.message
                    current.currentGalleryID = nil
                    current.updatedAt = Date()
                    storedSnapshot = current
                    try? persist()
                    publish()
                } else {
                    fail(taskID: taskID, gid: current.galleries[index].gid, message: error.message)
                    return
                }
            } catch {
                guard let gallery = storedSnapshot?.galleries[safe: index] else { return }
                fail(
                    taskID: taskID,
                    gid: gallery.gid,
                    message: Self.message(for: error)
                )
                return
            }
        }
    }

    private func migrateGallery(taskID: UUID, index: Int) async throws {
        guard var snapshot = storedSnapshot,
              snapshot.id == taskID,
              snapshot.galleries.indices.contains(index) else {
            throw CancellationError()
        }
        let gallery = snapshot.galleries[index]
        snapshot.currentGalleryID = gallery.gid
        snapshot.errorMessage = nil
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try persist()
        publish()

        switch snapshot.request.direction {
        case .localToSMB:
            try await migrateLocalToSMB(taskID: taskID, index: index)
        case .smbToLocal:
            try await migrateSMBToLocal(taskID: taskID, index: index)
        }
    }

    private func migrateLocalToSMB(taskID: UUID, index: Int) async throws {
        guard let snapshot = storedSnapshot, snapshot.id == taskID else {
            throw CancellationError()
        }
        var gallery = snapshot.galleries[index]
        let originals = try localOriginalsDirectory(gallery)

        if gallery.state == .pending || gallery.state == .copying {
            let files = try localImageFiles(at: originals, gid: gallery.gid)
            let totalBytes = try files.reduce(Int64(0)) { result, url in
                result + Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }
            try updateGallery(taskID: taskID, index: index) {
                $0.state = .copying
                $0.totalFiles = files.count
                $0.totalBytes = totalBytes
                $0.copiedFiles = 0
                $0.copiedBytes = 0
                $0.currentFile = nil
            }
            try await smbStorage.commitDownload(SMBDownloadCommitRequest(
                galleryID: gallery.gid,
                directoryName: gallery.directoryName,
                profileID: snapshot.request.smbProfileID,
                localOriginalsDirectory: originals
            )) { [weak self] fileName, completedFiles, completedBytes in
                try? await self?.recordProgress(
                    taskID: taskID,
                    index: index,
                    fileName: fileName,
                    completedFiles: completedFiles,
                    completedBytes: completedBytes
                )
            }
            // Once the remote move has committed, finish this gallery even if cancellation was
            // requested concurrently; stopping between binding switch and cleanup is unsafe.
            try updateGallery(taskID: taskID, index: index) {
                $0.state = .readyToSwitch
                $0.copiedFiles = $0.totalFiles
                $0.copiedBytes = $0.totalBytes
                $0.currentFile = nil
            }
            gallery = try currentGallery(taskID: taskID, index: index)
        }

        if gallery.state == .readyToSwitch {
            try await synchronizer.applyStorageMigrationBinding(
                gid: gallery.gid,
                directoryName: gallery.directoryName,
                smbProfileID: snapshot.request.smbProfileID
            )
            try updateGallery(taskID: taskID, index: index) { $0.state = .cleanup }
            gallery = try currentGallery(taskID: taskID, index: index)
        }

        if gallery.state == .cleanup {
            try removeLocalOriginals(at: originals)
            try completeGallery(taskID: taskID, index: index)
        }
    }

    private func migrateSMBToLocal(taskID: UUID, index: Int) async throws {
        guard let snapshot = storedSnapshot, snapshot.id == taskID else {
            throw CancellationError()
        }
        var gallery = snapshot.galleries[index]
        let originals = try localOriginalsDirectory(gallery, createsIfNeeded: true)

        if gallery.state == .pending || gallery.state == .copying {
            let entries: [SMBResourceEntry]
            do {
                entries = try await smbStorage.migrationOriginals(
                    profileID: snapshot.request.smbProfileID,
                    directoryName: gallery.directoryName
                )
            } catch AppError.file(.notFound) {
                throw SkippableGalleryError(message: "图库 \(gallery.gid) 的 NAS 原图目录不存在")
            }
            guard !entries.isEmpty else {
                throw SkippableGalleryError(message: "图库 \(gallery.gid) 没有可迁移的 NAS 原图")
            }
            guard entries.allSatisfy({ $0.byteCount > 0 }) else {
                throw SkippableGalleryError(message: "图库 \(gallery.gid) 含有无效的空文件")
            }
            let totalBytes = entries.reduce(Int64(0)) { $0 + $1.byteCount }
            try updateGallery(taskID: taskID, index: index) {
                $0.state = .copying
                $0.totalFiles = entries.count
                $0.totalBytes = totalBytes
            }
            var completedBytes: Int64 = 0
            for (offset, entry) in entries.enumerated() {
                try Task.checkCancellation()
                try await copyRemoteOriginal(
                    entry,
                    profileID: snapshot.request.smbProfileID,
                    gallery: gallery,
                    destinationDirectory: originals,
                    completedFilesBefore: offset,
                    completedBytesBefore: completedBytes,
                    taskID: taskID,
                    index: index
                )
                completedBytes += entry.byteCount
                try await recordProgress(
                    taskID: taskID,
                    index: index,
                    fileName: entry.relativePath,
                    completedFiles: offset + 1,
                    completedBytes: completedBytes
                )
            }
            try updateGallery(taskID: taskID, index: index) {
                $0.state = .readyToSwitch
                $0.copiedFiles = $0.totalFiles
                $0.copiedBytes = $0.totalBytes
                $0.currentFile = nil
            }
            gallery = try currentGallery(taskID: taskID, index: index)
        }

        if gallery.state == .readyToSwitch {
            try await synchronizer.applyStorageMigrationBinding(
                gid: gallery.gid,
                directoryName: gallery.directoryName,
                smbProfileID: nil
            )
            try updateGallery(taskID: taskID, index: index) { $0.state = .cleanup }
            gallery = try currentGallery(taskID: taskID, index: index)
        }

        if gallery.state == .cleanup {
            try await smbStorage.removeMigratedRemoteGallery(
                galleryID: gallery.gid,
                directoryName: gallery.directoryName,
                profileID: snapshot.request.smbProfileID
            )
            try completeGallery(taskID: taskID, index: index)
        }
    }

    private func copyRemoteOriginal(
        _ entry: SMBResourceEntry,
        profileID: String,
        gallery: StorageMigrationGallerySnapshot,
        destinationDirectory: URL,
        completedFilesBefore: Int,
        completedBytesBefore: Int64,
        taskID: UUID,
        index: Int
    ) async throws {
        let name = try validatedFileName(entry.relativePath)
        let destination = destinationDirectory.appendingPathComponent(name, isDirectory: false)
        if try regularFileSize(at: destination) == entry.byteCount { return }

        let partial = destinationDirectory.appendingPathComponent(
            name + ".ehmigrate.part",
            isDirectory: false
        )
        var offset = max(0, try regularFileSize(at: partial) ?? 0)
        if offset > entry.byteCount {
            try fileManager.removeItem(at: partial)
            offset = 0
        }
        if !fileManager.fileExists(atPath: partial.path) {
            guard fileManager.createFile(atPath: partial.path, contents: nil) else {
                throw AppError.file(.notWritable)
            }
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: partial)
            try handle.seek(toOffset: UInt64(offset))
        } catch {
            throw AppError.file(.notWritable)
        }
        defer { try? handle.close() }

        let chunkSize = 1_024 * 1_024
        while offset < entry.byteCount {
            try Task.checkCancellation()
            let length = Int(min(Int64(chunkSize), entry.byteCount - offset))
            let data = try await smbStorage.readMigrationOriginal(
                profileID: profileID,
                directoryName: gallery.directoryName,
                fileName: name,
                range: try GalleryResourceReadRange(offset: offset, length: length)
            )
            guard !data.isEmpty, data.count <= length,
                  offset + Int64(data.count) <= entry.byteCount else {
                throw AppError.file(.corrupt)
            }
            do {
                try handle.write(contentsOf: data)
            } catch {
                throw AppError.file(.notWritable)
            }
            offset += Int64(data.count)
            try await recordProgress(
                taskID: taskID,
                index: index,
                fileName: name,
                completedFiles: completedFilesBefore,
                completedBytes: completedBytesBefore + offset
            )
        }
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            throw AppError.file(.notWritable)
        }
        guard try regularFileSize(at: partial) == entry.byteCount else {
            throw AppError.file(.corrupt)
        }
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func recordProgress(
        taskID: UUID,
        index: Int,
        fileName: String,
        completedFiles: Int,
        completedBytes: Int64
    ) async throws {
        try updateGallery(taskID: taskID, index: index) {
            $0.state = .copying
            $0.currentFile = fileName
            $0.copiedFiles = min(max(0, completedFiles), $0.totalFiles)
            $0.copiedBytes = min(max(0, completedBytes), $0.totalBytes)
        }
    }

    private func updateGallery(
        taskID: UUID,
        index: Int,
        mutation: (inout StorageMigrationGallerySnapshot) -> Void
    ) throws {
        guard var snapshot = storedSnapshot,
              snapshot.id == taskID,
              snapshot.galleries.indices.contains(index) else {
            throw CancellationError()
        }
        mutation(&snapshot.galleries[index])
        snapshot.currentGalleryID = snapshot.galleries[index].gid
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try persist()
        publish()
    }

    private func currentGallery(taskID: UUID, index: Int) throws
        -> StorageMigrationGallerySnapshot {
        guard let snapshot = storedSnapshot,
              snapshot.id == taskID,
              snapshot.galleries.indices.contains(index) else {
            throw CancellationError()
        }
        return snapshot.galleries[index]
    }

    private func completeGallery(taskID: UUID, index: Int) throws {
        try updateGallery(taskID: taskID, index: index) {
            $0.state = .completed
            $0.copiedFiles = $0.totalFiles
            $0.copiedBytes = $0.totalBytes
            $0.currentFile = nil
            $0.message = nil
        }
        guard var snapshot = storedSnapshot, snapshot.id == taskID else { return }
        snapshot.currentGalleryID = nil
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try persist()
        publish()
    }

    private func fail(taskID: UUID, gid: Int64, message: String) {
        guard var snapshot = storedSnapshot, snapshot.id == taskID else { return }
        snapshot.state = .failed
        snapshot.currentGalleryID = gid
        snapshot.errorMessage = message
        if let index = snapshot.galleries.firstIndex(where: { $0.gid == gid }) {
            snapshot.galleries[index].message = message
        }
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try? persist()
        publish()
    }

    private func discardCurrentPartialWork(_ snapshot: StorageMigrationSnapshot) async {
        guard let gid = snapshot.currentGalleryID,
              let gallery = snapshot.galleries.first(where: { $0.gid == gid }) else { return }
        switch snapshot.request.direction {
        case .localToSMB:
            await smbStorage.discardUnpromotedCommit(
                galleryID: gid,
                profileID: snapshot.request.smbProfileID
            )
        case .smbToLocal:
            guard let originals = try? localOriginalsDirectory(gallery) else { return }
            let urls = (try? fileManager.contentsOfDirectory(
                at: originals,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in urls where url.lastPathComponent.hasSuffix(".ehmigrate.part") {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    private func restoreIfNeeded() throws {
        guard !didRestore else { return }
        didRestore = true
        try ensureStateRoot()
        guard fileManager.fileExists(atPath: stateURL.path) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let envelope = try decoder.decode(Envelope.self, from: Data(contentsOf: stateURL))
            guard envelope.version == Envelope.currentVersion else {
                throw AppError.file(.invalidFormat)
            }
            storedSnapshot = envelope.snapshot
            if storedSnapshot?.state == .running {
                storedSnapshot?.state = .paused
                storedSnapshot?.errorMessage = "应用曾在迁移期间退出，可从保存的画廊继续"
                storedSnapshot?.updatedAt = Date()
                try persist()
            }
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.corrupt)
        }
    }

    private func persist() throws {
        guard let snapshot = storedSnapshot else { return }
        try ensureStateRoot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        do {
            try encoder.encode(Envelope(snapshot: snapshot)).write(to: stateURL, options: [.atomic])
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

    private func localOriginalsDirectory(
        _ gallery: StorageMigrationGallerySnapshot,
        createsIfNeeded: Bool = false
    ) throws -> URL {
        let directoryName = try validatedDirectoryName(gallery.directoryName)
        let directory = localDownloadRoot.appendingPathComponent(directoryName, isDirectory: true)
        let originals = directory.appendingPathComponent("originals", isDirectory: true)
        if createsIfNeeded {
            do {
                try fileManager.createDirectory(at: originals, withIntermediateDirectories: true)
            } catch {
                throw AppError.file(.notWritable)
            }
        }
        return originals
    }

    private func localImageFiles(at originals: URL, gid: Int64) throws -> [URL] {
        guard (try? originals.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw SkippableGalleryError(message: "图库 \(gid) 的本地原图目录不存在")
        }
        let files: [URL]
        do {
            files = try fileManager.contentsOfDirectory(
                at: originals,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ).filter {
                Self.supportedImageExtensions.contains($0.pathExtension.lowercased())
                    && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        } catch {
            throw AppError.file(.notReadable)
        }
        guard !files.isEmpty else {
            throw SkippableGalleryError(message: "图库 \(gid) 没有可迁移的本地原图")
        }
        return files
    }

    private func removeLocalOriginals(at originals: URL) throws {
        guard fileManager.fileExists(atPath: originals.path) else { return }
        do {
            for url in try fileManager.contentsOfDirectory(
                at: originals,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) where Self.supportedImageExtensions.contains(url.pathExtension.lowercased()) {
                try fileManager.removeItem(at: url)
            }
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func regularFileSize(at url: URL) throws -> Int64? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let attributes = try fileManager.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw AppError.file(.conflict)
            }
            return (attributes[.size] as? NSNumber)?.int64Value ?? 0
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.notReadable)
        }
    }

    private func validatedDirectoryName(_ value: String) throws -> String {
        let normalized = try SMBPath.validated(value, allowsEmpty: false)
        guard !normalized.contains("/") else { throw AppError.file(.invalidFormat) }
        return normalized
    }

    private func validatedFileName(_ value: String) throws -> String {
        let normalized = try SMBPath.validated(value, allowsEmpty: false)
        guard !normalized.contains("/"),
              Self.supportedImageExtensions.contains(
                URL(fileURLWithPath: normalized).pathExtension.lowercased()
              ) else { throw AppError.file(.invalidFormat) }
        return normalized
    }

    private func publish() {
        for observer in observers.values { observer.yield(storedSnapshot) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers.removeValue(forKey: identifier)
    }

    private static func message(for error: any Error) -> String {
        guard let error = error as? AppError else {
            return error is CancellationError ? "迁移已取消" : "迁移失败，请稍后重试"
        }
        return switch error {
        case .authentication: "SMB 凭据已失效，请先重新测试配置"
        case .network(.offline): "NAS 当前离线，连接恢复后可继续"
        case .network(.timeout): "NAS 响应超时，可稍后继续"
        case .network(.connectionLost): "SMB 连接中断，可从当前画廊继续"
        case .permission: "没有读取源目录或写入目标目录的权限"
        case .storageFull: "目标存储空间不足"
        case .file(.notFound): "源画廊或目标目录不存在"
        case .file(.notReadable): "无法读取迁移源文件"
        case .file(.notWritable): "无法写入迁移目标"
        case .file(.corrupt), .file(.invalidFormat): "图库文件无效或已损坏"
        case .cancelled: "迁移已取消"
        default: "迁移失败，请检查存储状态后重试"
        }
    }

    private static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"
    ]
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
