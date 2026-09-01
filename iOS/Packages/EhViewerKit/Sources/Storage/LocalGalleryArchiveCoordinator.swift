import Domain
import Foundation

/// Persistent foreground queue that exports every completed local gallery as an independent ZIP.
/// Committed archives are never rolled back; only the current `.part` is rebuilt after interruption.
public actor LocalGalleryArchiveCoordinator: LocalGalleryArchiveControlling {
    private struct Envelope: Codable, Sendable {
        static let currentVersion = 1

        var version = currentVersion
        var snapshot: LocalGalleryArchiveSnapshot
    }

    private struct SourceInventory: Sendable {
        var entries: [StoredZIPArchiveWriter.Entry]
        var totalBytes: Int64
    }

    private let repository: any DownloadMaintenanceRepository
    private let localDownloadRoot: URL
    private let destinationRoot: URL
    private let stateRoot: URL
    private let stateURL: URL
    private let fileManager: FileManager
    private let minimumFreeSpaceReserve: Int64
    private let capacityProvider: @Sendable (URL) throws -> Int64?
    private var storedSnapshot: LocalGalleryArchiveSnapshot?
    private var didRestore = false
    private var worker: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<LocalGalleryArchiveSnapshot?>.Continuation] = [:]
    private var lastPersistedCompletedFiles: [Int64: Int] = [:]

    public init(
        repository: any DownloadMaintenanceRepository,
        localDownloadRoot: URL,
        destinationRoot: URL,
        stateRoot: URL? = nil,
        fileManager: FileManager = .default,
        minimumFreeSpaceReserve: Int64 = 32 * 1_024 * 1_024,
        capacityProvider: (@Sendable (URL) throws -> Int64?)? = nil
    ) {
        self.repository = repository
        self.localDownloadRoot = localDownloadRoot.standardizedFileURL
        self.destinationRoot = destinationRoot.standardizedFileURL
        let root = stateRoot?.standardizedFileURL
            ?? localDownloadRoot.standardizedFileURL
                .appendingPathComponent(".LocalGalleryArchive", isDirectory: true)
        self.stateRoot = root
        stateURL = root.appendingPathComponent("task-v1.json", isDirectory: false)
        self.fileManager = fileManager
        self.minimumFreeSpaceReserve = max(0, minimumFreeSpaceReserve)
        self.capacityProvider = capacityProvider ?? Self.availableCapacity
    }

    public func restoreAfterLaunch() async {
        do { try restoreIfNeeded() }
        catch { return }
    }

    public func snapshot() async -> LocalGalleryArchiveSnapshot? {
        try? restoreIfNeeded()
        return storedSnapshot
    }

    public func updates() async -> AsyncStream<LocalGalleryArchiveSnapshot?> {
        try? restoreIfNeeded()
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<LocalGalleryArchiveSnapshot?>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(storedSnapshot)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    public func start() async throws {
        try restoreIfNeeded()
        if let state = storedSnapshot?.state,
           state == .running || state == .paused || state == .failed {
            throw AppError.file(.conflict)
        }
        try prepareDirectories()

        let downloads = try await repository.maintenanceDownloads()
        let downloadsByID = Dictionary(uniqueKeysWithValues: downloads.map { ($0.gid, $0) })
        let finishedIDs = Set(downloads.lazy.filter { $0.state == .finished }.map(\.gid))
        let bindings = try await repository.maintenanceDirectoryBindings()
        let galleries = try bindings.compactMap { binding
            -> LocalGalleryArchiveGallerySnapshot? in
            guard finishedIDs.contains(binding.gid),
                  binding.storageType != DownloadDirectoryBinding.smbStorageType,
                  let rawDirectory = binding.directoryName else { return nil }
            let directory = try validatedDirectoryName(rawDirectory)
            let title = downloadsByID[binding.gid]?.title
                ?? downloadsByID[binding.gid]?.titleJpn
                ?? "Gallery"
            let inventory = try? sourceInventory(directoryName: directory)
            return LocalGalleryArchiveGallerySnapshot(
                gid: binding.gid,
                title: title,
                directoryName: directory,
                archiveFileName: Self.archiveFileName(gid: binding.gid, title: title),
                totalFiles: inventory?.entries.count ?? 0,
                totalBytes: inventory?.totalBytes ?? 0
            )
        }.sorted { $0.gid < $1.gid }
        guard !galleries.isEmpty else { throw AppError.file(.notFound) }

        let now = Date()
        var snapshot = LocalGalleryArchiveSnapshot(
            state: .running,
            galleries: galleries,
            availableCapacity: try capacityProvider(destinationRoot),
            requiredCapacity: galleries.map(requiredCapacity).max(),
            createdAt: now,
            updatedAt: now
        )
        storedSnapshot = snapshot
        lastPersistedCompletedFiles = [:]
        try persist()
        publish()

        if let available = snapshot.availableCapacity,
           let required = snapshot.requiredCapacity,
           available < required {
            snapshot.state = .failed
            let failedID = galleries.max(by: {
                requiredCapacity($0) < requiredCapacity($1)
            })?.gid
            snapshot.currentGalleryID = failedID
            if let failedID,
               let index = snapshot.galleries.firstIndex(where: { $0.gid == failedID }) {
                snapshot.galleries[index].state = .failed
                snapshot.galleries[index].errorMessage = Self.message(for: AppError.storageFull)
            }
            snapshot.errorMessage = Self.message(for: AppError.storageFull)
            snapshot.updatedAt = Date()
            storedSnapshot = snapshot
            try persist()
            publish()
            throw AppError.storageFull
        }
        scheduleWorker()
    }

    public func pause() async {
        guard var snapshot = storedSnapshot, snapshot.state == .running else { return }
        if let gid = snapshot.currentGalleryID,
           let index = snapshot.galleries.firstIndex(where: { $0.gid == gid }),
           snapshot.galleries[index].state == .archiving {
            resetForRetry(&snapshot.galleries[index])
        }
        snapshot.state = .paused
        snapshot.errorMessage = nil
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try? persist()
        publish()
        let active = worker
        active?.cancel()
        await active?.value
        recoverTemporaryArtifacts(for: snapshot)
    }

    public func resume() async throws {
        try restoreIfNeeded()
        guard var snapshot = storedSnapshot,
              snapshot.state == .paused || snapshot.state == .failed else {
            throw AppError.file(.conflict)
        }
        if let active = worker { await active.value }
        if let gid = snapshot.currentGalleryID,
           let index = snapshot.galleries.firstIndex(where: { $0.gid == gid }),
           snapshot.galleries[index].state == .failed
                || snapshot.galleries[index].state == .archiving {
            resetForRetry(&snapshot.galleries[index])
        }
        snapshot.availableCapacity = try capacityProvider(destinationRoot)
        snapshot.requiredCapacity = snapshot.galleries
            .first(where: { $0.state == .pending })
            .map(requiredCapacity)
        if let available = snapshot.availableCapacity,
           let required = snapshot.requiredCapacity,
           available < required {
            snapshot.state = .failed
            snapshot.errorMessage = Self.message(for: AppError.storageFull)
            snapshot.updatedAt = Date()
            storedSnapshot = snapshot
            try persist()
            publish()
            throw AppError.storageFull
        }
        snapshot.state = .running
        snapshot.currentGalleryID = nil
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
        if let gid = snapshot.currentGalleryID,
           let index = snapshot.galleries.firstIndex(where: { $0.gid == gid }),
           snapshot.galleries[index].state == .archiving {
            resetForRetry(&snapshot.galleries[index])
        }
        snapshot.state = .cancelled
        snapshot.errorMessage = nil
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try? persist()
        publish()
        let active = worker
        active?.cancel()
        await active?.value
        recoverTemporaryArtifacts(for: snapshot)
    }

    public func skipFailedGallery() async throws {
        try restoreIfNeeded()
        guard var snapshot = storedSnapshot,
              snapshot.state == .failed,
              let gid = snapshot.currentGalleryID,
              let index = snapshot.galleries.firstIndex(where: { $0.gid == gid }),
              snapshot.galleries[index].state == .failed else {
            throw AppError.file(.conflict)
        }
        snapshot.galleries[index].state = .skipped
        snapshot.galleries[index].currentFile = nil
        snapshot.currentGalleryID = nil
        snapshot.state = .running
        snapshot.errorMessage = nil
        snapshot.requiredCapacity = snapshot.galleries
            .first(where: { $0.state == .pending })
            .map(requiredCapacity)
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
        worker = Task { [weak self] in await self?.run(taskID: taskID) }
    }

    private func run(taskID: UUID) async {
        defer { worker = nil }
        while let snapshot = storedSnapshot,
              snapshot.id == taskID,
              snapshot.state == .running {
            guard let index = snapshot.galleries.firstIndex(where: { $0.state == .pending }) else {
                var completed = snapshot
                completed.state = .completed
                completed.currentGalleryID = nil
                completed.requiredCapacity = nil
                completed.errorMessage = nil
                completed.updatedAt = Date()
                storedSnapshot = completed
                try? persist()
                publish()
                return
            }
            let gid = snapshot.galleries[index].gid
            do {
                try await archiveGallery(taskID: taskID, galleryID: gid)
            } catch is CancellationError {
                return
            } catch {
                guard var current = storedSnapshot,
                      current.id == taskID,
                      current.state == .running,
                      let currentIndex = current.galleries.firstIndex(where: { $0.gid == gid })
                else { return }
                current.galleries[currentIndex].state = .failed
                current.galleries[currentIndex].currentFile = nil
                current.galleries[currentIndex].errorMessage = Self.message(for: error)
                current.state = .failed
                current.currentGalleryID = gid
                current.errorMessage = Self.message(for: error)
                current.updatedAt = Date()
                storedSnapshot = current
                try? persist()
                publish()
                recoverTemporaryArtifacts(for: current)
                return
            }
        }
    }

    private func archiveGallery(taskID: UUID, galleryID: Int64) async throws {
        guard var snapshot = storedSnapshot,
              snapshot.id == taskID,
              snapshot.state == .running,
              let index = snapshot.galleries.firstIndex(where: { $0.gid == galleryID }) else {
            throw CancellationError()
        }
        let gallery = snapshot.galleries[index]
        let inventory = try sourceInventory(directoryName: gallery.directoryName)
        guard !inventory.entries.isEmpty else { throw AppError.file(.emptyArchive) }

        snapshot.galleries[index].state = .archiving
        snapshot.galleries[index].totalFiles = inventory.entries.count
        snapshot.galleries[index].archivedFiles = 0
        snapshot.galleries[index].totalBytes = inventory.totalBytes
        snapshot.galleries[index].archivedBytes = 0
        snapshot.galleries[index].currentFile = inventory.entries.first?.name
        snapshot.galleries[index].errorMessage = nil
        snapshot.currentGalleryID = galleryID
        snapshot.availableCapacity = try capacityProvider(destinationRoot)
        snapshot.requiredCapacity = requiredCapacity(snapshot.galleries[index])
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        if let available = snapshot.availableCapacity,
           let required = snapshot.requiredCapacity,
           available < required {
            throw AppError.storageFull
        }
        try persist()
        publish()

        let finalURL = destinationRoot.appendingPathComponent(gallery.archiveFileName)
        let temporaryURL = temporaryURL(for: gallery.archiveFileName)
        recoverTemporaryArtifacts(finalURL: finalURL, temporaryURL: temporaryURL)
        try await StoredZIPArchiveWriter.write(
            entries: inventory.entries,
            to: temporaryURL
        ) { [self] progress in
            try await apply(
                progress: progress,
                taskID: taskID,
                galleryID: galleryID
            )
        }
        try Task.checkCancellation()
        guard storedSnapshot?.id == taskID,
              storedSnapshot?.state == .running else { throw CancellationError() }

        let archiveSize = try fileByteCount(temporaryURL)
        let container = try ZIPArchiveContainer(
            url: temporaryURL,
            maximumArchiveByteCount: max(1, archiveSize),
            maximumEntryByteCount: Int64(UInt32.max)
        )
        let writtenEntries = await container.entries()
        guard writtenEntries.map(\.path) == inventory.entries.map(\.name),
              writtenEntries.map(\.uncompressedByteCount)
                == inventory.entries.map(\.byteCount) else {
            throw AppError.file(.corrupt)
        }
        try commit(temporaryURL: temporaryURL, finalURL: finalURL)

        guard var completed = storedSnapshot,
              completed.id == taskID,
              completed.state == .running,
              let completedIndex = completed.galleries.firstIndex(where: {
                  $0.gid == galleryID
              }) else { throw CancellationError() }
        completed.galleries[completedIndex].state = .completed
        completed.galleries[completedIndex].archivedFiles = inventory.entries.count
        completed.galleries[completedIndex].archivedBytes = inventory.totalBytes
        completed.galleries[completedIndex].currentFile = nil
        completed.galleries[completedIndex].errorMessage = nil
        completed.currentGalleryID = nil
        completed.availableCapacity = try? capacityProvider(destinationRoot)
        completed.requiredCapacity = completed.galleries
            .first(where: { $0.state == .pending })
            .map(requiredCapacity)
        completed.updatedAt = Date()
        storedSnapshot = completed
        try persist()
        publish()
    }

    private func apply(
        progress: StoredZIPArchiveWriter.Progress,
        taskID: UUID,
        galleryID: Int64
    ) throws {
        try Task.checkCancellation()
        guard var snapshot = storedSnapshot,
              snapshot.id == taskID,
              snapshot.state == .running,
              snapshot.currentGalleryID == galleryID,
              let index = snapshot.galleries.firstIndex(where: { $0.gid == galleryID }),
              snapshot.galleries[index].state == .archiving else {
            throw CancellationError()
        }
        snapshot.galleries[index].archivedFiles = min(
            snapshot.galleries[index].totalFiles,
            max(0, progress.completedFiles)
        )
        snapshot.galleries[index].archivedBytes = min(
            snapshot.galleries[index].totalBytes,
            max(0, progress.completedBytes)
        )
        snapshot.galleries[index].currentFile = progress.currentFile
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        if progress.completedFiles > (lastPersistedCompletedFiles[galleryID] ?? -1) {
            try persist()
            lastPersistedCompletedFiles[galleryID] = progress.completedFiles
        }
        publish()
    }

    private func sourceInventory(directoryName: String) throws -> SourceInventory {
        let directory = try sourceOriginalsDirectory(directoryName: directoryName)
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [
                    .isRegularFileKey, .fileSizeKey, .contentModificationDateKey
                ],
                options: [.skipsHiddenFiles]
            )
        } catch { throw AppError.file(.notReadable) }
        let supported = Set(["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"])
        var entries: [StoredZIPArchiveWriter.Entry] = []
        var totalBytes: Int64 = 0
        for url in urls where supported.contains(url.pathExtension.lowercased()) {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [
                    .isRegularFileKey, .fileSizeKey, .contentModificationDateKey
                ])
            } catch { throw AppError.file(.notReadable) }
            guard values.isRegularFile == true,
                  let byteCount = values.fileSize,
                  byteCount >= 0 else { continue }
            let next = totalBytes.addingReportingOverflow(Int64(byteCount))
            guard !next.overflow else { throw AppError.unsupported(.archiveFormat) }
            totalBytes = next.partialValue
            entries.append(StoredZIPArchiveWriter.Entry(
                sourceURL: url,
                name: url.lastPathComponent,
                byteCount: Int64(byteCount),
                modifiedAt: values.contentModificationDate
            ))
        }
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard Set(entries.map(\.name)).count == entries.count else {
            throw AppError.file(.conflict)
        }
        return SourceInventory(entries: entries, totalBytes: totalBytes)
    }

    private func sourceOriginalsDirectory(directoryName: String) throws -> URL {
        let normalized = try validatedDirectoryName(directoryName)
        return localDownloadRoot
            .appendingPathComponent(normalized, isDirectory: true)
            .appendingPathComponent("originals", isDirectory: true)
    }

    private func validatedDirectoryName(_ value: String) throws -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty,
              normalized != ".", normalized != "..",
              !normalized.contains("/"), !normalized.contains("\\") else {
            throw AppError.file(.invalidFormat)
        }
        let candidate = localDownloadRoot.appendingPathComponent(normalized).standardizedFileURL
        guard candidate.deletingLastPathComponent() == localDownloadRoot else {
            throw AppError.file(.invalidFormat)
        }
        return normalized
    }

    private func requiredCapacity(_ gallery: LocalGalleryArchiveGallerySnapshot) -> Int64 {
        let names = Int64(max(0, gallery.totalFiles)) * 512
        let overhead = names.addingReportingOverflow(64 * 1_024)
        let archive = gallery.totalBytes.addingReportingOverflow(
            overhead.overflow ? Int64.max : overhead.partialValue
        )
        let withReserve = (archive.overflow ? Int64.max : archive.partialValue)
            .addingReportingOverflow(minimumFreeSpaceReserve)
        return withReserve.overflow ? Int64.max : max(0, withReserve.partialValue)
    }

    private func commit(temporaryURL: URL, finalURL: URL) throws {
        let backupURL = backupURL(for: finalURL)
        do {
            if fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.removeItem(at: backupURL)
            }
            if fileManager.fileExists(atPath: finalURL.path) {
                try fileManager.moveItem(at: finalURL, to: backupURL)
            }
            do {
                try fileManager.moveItem(at: temporaryURL, to: finalURL)
            } catch {
                if fileManager.fileExists(atPath: backupURL.path),
                   !fileManager.fileExists(atPath: finalURL.path) {
                    try? fileManager.moveItem(at: backupURL, to: finalURL)
                }
                throw error
            }
            if fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.removeItem(at: backupURL)
            }
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func prepareDirectories() throws {
        do {
            try fileManager.createDirectory(at: stateRoot, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDestination = destinationRoot
            try? mutableDestination.setResourceValues(values)
        } catch { throw AppError.file(.notWritable) }
    }

    private func restoreIfNeeded() throws {
        guard !didRestore else { return }
        try prepareDirectories()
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
            var snapshot = envelope.snapshot
            guard Set(snapshot.galleries.map(\.gid)).count == snapshot.galleries.count else {
                throw AppError.file(.corrupt)
            }
            for gallery in snapshot.galleries {
                _ = try validatedDirectoryName(gallery.directoryName)
                guard gallery.archiveFileName == Self.archiveFileName(
                    gid: gallery.gid,
                    title: gallery.title
                ) else { throw AppError.file(.corrupt) }
            }
            if snapshot.state == .running {
                snapshot.state = .paused
                snapshot.errorMessage = "应用退出时归档未完成，可继续执行"
                if let gid = snapshot.currentGalleryID,
                   let index = snapshot.galleries.firstIndex(where: { $0.gid == gid }) {
                    resetForRetry(&snapshot.galleries[index])
                }
                snapshot.updatedAt = Date()
            }
            storedSnapshot = snapshot
            recoverTemporaryArtifacts(for: snapshot)
            didRestore = true
            if snapshot != envelope.snapshot { try persist() }
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.corrupt)
        }
    }

    private func persist() throws {
        guard let snapshot = storedSnapshot else { return }
        try prepareDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        do {
            try encoder.encode(Envelope(snapshot: snapshot))
                .write(to: stateURL, options: [.atomic])
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func recoverTemporaryArtifacts(for snapshot: LocalGalleryArchiveSnapshot) {
        for gallery in snapshot.galleries {
            let finalURL = destinationRoot.appendingPathComponent(gallery.archiveFileName)
            recoverTemporaryArtifacts(
                finalURL: finalURL,
                temporaryURL: temporaryURL(for: gallery.archiveFileName)
            )
        }
    }

    private func recoverTemporaryArtifacts(finalURL: URL, temporaryURL: URL) {
        let backupURL = backupURL(for: finalURL)
        if fileManager.fileExists(atPath: backupURL.path) {
            if fileManager.fileExists(atPath: finalURL.path) {
                try? fileManager.removeItem(at: backupURL)
            } else {
                try? fileManager.moveItem(at: backupURL, to: finalURL)
            }
        }
        if fileManager.fileExists(atPath: temporaryURL.path) {
            try? fileManager.removeItem(at: temporaryURL)
        }
    }

    private func temporaryURL(for fileName: String) -> URL {
        destinationRoot.appendingPathComponent(".\(fileName).ehviewer.part")
    }

    private func backupURL(for finalURL: URL) -> URL {
        finalURL.appendingPathExtension("ehviewer.old")
    }

    private func fileByteCount(_ url: URL) throws -> Int64 {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize else {
                throw AppError.file(.notReadable)
            }
            return Int64(size)
        } catch let error as AppError { throw error }
        catch { throw AppError.file(.notReadable) }
    }

    private func resetForRetry(_ gallery: inout LocalGalleryArchiveGallerySnapshot) {
        gallery.state = .pending
        gallery.archivedFiles = 0
        gallery.archivedBytes = 0
        gallery.currentFile = nil
        gallery.errorMessage = nil
        lastPersistedCompletedFiles[gallery.gid] = nil
    }

    private func publish() {
        for continuation in observers.values { continuation.yield(storedSnapshot) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers[identifier] = nil
    }

    nonisolated static func archiveFileName(gid: Int64, title: String) -> String {
        let normalized = title.precomposedStringWithCanonicalMapping
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|")
            .union(.controlCharacters)
            .union(.newlines)
        var result = ""
        var lastWasReplacement = false
        for scalar in normalized.unicodeScalars {
            if invalid.contains(scalar) {
                if !lastWasReplacement { result.append("_") }
                lastWasReplacement = true
            } else {
                result.unicodeScalars.append(scalar)
                lastWasReplacement = false
            }
        }
        result = result.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ".")))
        if result.isEmpty { result = "Gallery" }
        let prefix = "\(gid)-"
        let suffix = ".zip"
        let maximumBytes = 220 - prefix.utf8.count - suffix.utf8.count
        while result.utf8.count > maximumBytes, !result.isEmpty {
            result.removeLast()
        }
        result = result.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ".")))
        if result.isEmpty { result = "Gallery" }
        return prefix + result + suffix
    }

    private nonisolated static func availableCapacity(at url: URL) throws -> Int64? {
        do {
            let values = try url.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ])
            return values.volumeAvailableCapacityForImportantUsage
                ?? values.volumeAvailableCapacity.map(Int64.init)
        } catch { throw AppError.file(.notReadable) }
    }

    private static func message(for error: any Error) -> String {
        guard let error = error as? AppError else {
            return error is CancellationError ? "归档已取消" : "归档文件写入失败"
        }
        return switch error {
        case .storageFull: "剩余空间不足，请清理空间后重试"
        case .file(.notFound): "本地原图目录不存在"
        case .file(.notReadable): "无法读取本地原图"
        case .file(.notWritable): "无法写入归档目录"
        case .file(.emptyArchive): "画廊没有可归档的原图"
        case .file(.corrupt), .file(.invalidFormat): "生成的 ZIP 校验失败"
        case .file(.conflict): "归档中存在重名文件"
        case .unsupported(.archiveFormat): "画廊过大，当前 ZIP 格式无法保存"
        case .cancelled: "归档已取消"
        default: "归档文件写入失败"
        }
    }
}
