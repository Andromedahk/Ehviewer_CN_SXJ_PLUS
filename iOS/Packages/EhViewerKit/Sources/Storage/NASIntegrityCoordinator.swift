import Domain
import Foundation

/// Foreground NAS scanner and repair coordinator. Reports are persisted independently from the
/// download queue so a cancelled scan or failed repair remains reviewable after relaunch.
public actor NASIntegrityCoordinator: NASIntegrityControlling {
    private struct Envelope: Codable, Sendable {
        static let currentVersion = 1

        var version = currentVersion
        var snapshot: NASIntegritySnapshot
    }

    private struct ExpectedGallery: Sendable {
        var gallery: Gallery
        var directoryName: String
    }

    private let repository: any DownloadMaintenanceRepository
    private let downloadRepairer: any NASIntegrityDownloadRepairing
    private let detailRepository: any GalleryDetailRepository
    private let smbStorage: SMBStorageService
    private let deletionQueue: (any NASDeletionQueueing)?
    private let localDownloadRoot: URL
    private let stateRoot: URL
    private let stateURL: URL
    private let fileManager: FileManager
    private var storedSnapshot: NASIntegritySnapshot?
    private var didRestore = false
    private var worker: Task<Void, Never>?
    private var repairingIssueID: UUID?
    private var observers: [UUID: AsyncStream<NASIntegritySnapshot?>.Continuation] = [:]

    public init(
        repository: any DownloadMaintenanceRepository,
        downloadRepairer: any NASIntegrityDownloadRepairing,
        detailRepository: any GalleryDetailRepository,
        smbStorage: SMBStorageService,
        deletionQueue: (any NASDeletionQueueing)? = nil,
        localDownloadRoot: URL,
        stateRoot: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.repository = repository
        self.downloadRepairer = downloadRepairer
        self.detailRepository = detailRepository
        self.smbStorage = smbStorage
        self.deletionQueue = deletionQueue
        self.localDownloadRoot = localDownloadRoot.standardizedFileURL
        let root = stateRoot?.standardizedFileURL
            ?? localDownloadRoot.standardizedFileURL
                .appendingPathComponent(".NASIntegrity", isDirectory: true)
        self.stateRoot = root
        stateURL = root.appendingPathComponent("report-v1.json", isDirectory: false)
        self.fileManager = fileManager
    }

    public func restoreAfterLaunch() async {
        try? restoreIfNeeded()
    }

    public func snapshot() async -> NASIntegritySnapshot? {
        try? restoreIfNeeded()
        return storedSnapshot
    }

    public func updates() async -> AsyncStream<NASIntegritySnapshot?> {
        try? restoreIfNeeded()
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<NASIntegritySnapshot?>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(storedSnapshot)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    public func start(profileID: String) async throws {
        try restoreIfNeeded()
        guard storedSnapshot?.state != .running, repairingIssueID == nil else {
            throw AppError.file(.conflict)
        }
        let normalizedProfileID = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedProfileID.isEmpty,
              await smbStorage.smbProfiles().contains(where: { $0.id == normalizedProfileID }) else {
            throw AppError.file(.notFound)
        }
        // The profile lookup crosses an actor boundary. Re-check after returning so a repair or
        // another scan that started while suspended cannot be overwritten.
        guard storedSnapshot?.state != .running, repairingIssueID == nil else {
            throw AppError.file(.conflict)
        }
        if let active = worker {
            active.cancel()
            await active.value
        }
        storedSnapshot = NASIntegritySnapshot(
            profileID: normalizedProfileID,
            state: .running
        )
        try persist()
        publish()
        scheduleWorker()
    }

    public func cancel() async {
        guard var snapshot = storedSnapshot, snapshot.state == .running else { return }
        snapshot.state = .cancelled
        snapshot.errorMessage = "检测已停止，已保留部分结果"
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try? persist()
        publish()
        let active = worker
        active?.cancel()
        await active?.value
    }

    public func deleteIssue(id: UUID) async throws {
        try restoreIfNeeded()
        guard storedSnapshot?.state != .running, repairingIssueID == nil else {
            throw AppError.file(.conflict)
        }
        let issue = try actionableIssue(id: id)
        repairingIssueID = id
        defer { repairingIssueID = nil }
        do {
            try await queueOrMoveRemoteDirectoriesToTrash(issue)
            if issue.expectedEntry {
                try await downloadRepairer.removeDownloadForNASIntegrity(gid: issue.gid)
            }
            try updateIssue(id: id, status: .resolved, error: nil)
        } catch {
            try? updateIssue(id: id, status: .deleteFailed, error: Self.message(for: error))
            throw error
        }
    }

    public func redownloadIssue(id: UUID) async throws {
        try restoreIfNeeded()
        guard storedSnapshot?.state != .running, repairingIssueID == nil else {
            throw AppError.file(.conflict)
        }
        let issue = try actionableIssue(id: id)
        repairingIssueID = id
        defer { repairingIssueID = nil }
        guard issue.expectedEntry,
              var gallery = issue.gallery,
              let token = gallery.token, !token.isEmpty else {
            let error = AppError.file(.invalidFormat)
            try? updateIssue(
                id: id,
                status: .repairFailed,
                error: "本地缺少画廊 Token 或下载记录，无法自动重新下载"
            )
            throw error
        }
        try updateIssue(id: id, status: .checkingEH, error: nil)
        do {
            let detail = try await detailRepository.fetchGalleryDetail(
                gid: gallery.gid,
                token: token,
                forceRefresh: true
            )
            gallery = detail.gallery
            gallery.gid = issue.gid
            gallery.token = token
            guard gallery.pages > 0 else { throw AppError.remoteProtocolChanged }
            try await moveRemoteDirectoriesToTrash(issue)
            guard let profileID = storedSnapshot?.profileID else {
                throw AppError.file(.notFound)
            }
            try await downloadRepairer.redownloadForNASIntegrity(
                gallery: gallery,
                smbProfileID: profileID
            )
            try updateIssue(id: id, status: .redownloading, error: nil)
        } catch {
            try? updateIssue(id: id, status: .repairFailed, error: Self.message(for: error))
            throw error
        }
    }

    public func skipIssue(id: UUID) async throws {
        try restoreIfNeeded()
        guard storedSnapshot?.state != .running, repairingIssueID == nil else {
            throw AppError.file(.conflict)
        }
        _ = try actionableIssue(id: id)
        try updateIssue(id: id, status: .skipped, error: nil)
    }

    private func scheduleWorker() {
        guard worker == nil, storedSnapshot?.state == .running else { return }
        let scanID = storedSnapshot?.id
        worker = Task { [weak self] in
            guard let scanID else { return }
            await self?.run(scanID: scanID)
        }
    }

    private func run(scanID: UUID) async {
        defer { worker = nil }
        do {
            guard let profileID = storedSnapshot?.profileID else {
                throw AppError.file(.notFound)
            }
            let downloads = try await repository.maintenanceDownloads()
            let downloadByID = downloads.reduce(into: [Int64: DownloadInfo]()) {
                // SQLite normally guarantees one row per gid. Keeping the latest row here also
                // makes a damaged legacy database reportable instead of crashing the scan.
                $0[$1.gid] = $1
            }
            let finishedIDs = Set(downloads.lazy.filter { $0.state == .finished }.map(\.gid))
            let expected = try await repository.maintenanceDirectoryBindings().compactMap {
                binding -> ExpectedGallery? in
                guard finishedIDs.contains(binding.gid),
                      binding.storageType == DownloadDirectoryBinding.smbStorageType,
                      binding.storageProfileID == profileID,
                      let rawName = binding.directoryName,
                      let info = downloadByID[binding.gid],
                      let directoryName = try? validatedDirectoryName(rawName) else { return nil }
                return ExpectedGallery(gallery: info.gallery, directoryName: directoryName)
            }.sorted { $0.gallery.gid < $1.gallery.gid }

            let allDirectories = try await smbStorage.integrityRootDirectories(profileID: profileID)
            let nasDirectories = allDirectories.filter { Self.galleryID(from: $0) != nil }
            try mutateSnapshot(scanID: scanID) {
                $0.expectedGalleryCount = expected.count
                $0.nasGalleryCount = nasDirectories.count
            }

            let byName = Dictionary(uniqueKeysWithValues: nasDirectories.map { ($0, $0) })
            let byGID = Dictionary(grouping: nasDirectories, by: { Self.galleryID(from: $0)! })
            var consumed: Set<String> = []

            for value in expected {
                try Task.checkCancellation()
                guard storedSnapshot?.state == .running else { throw CancellationError() }
                var reasons: [NASIntegrityIssueReason] = []
                let manifests = localManifestState(
                    gallery: value.gallery,
                    directoryName: value.directoryName,
                    profileID: profileID
                )
                if !manifests.pageIsValid { reasons.append(.invalidPageManifest) }
                if !manifests.storageIsValid { reasons.append(.invalidStorageManifest) }

                var actual = byName[value.directoryName].flatMap {
                    consumed.contains($0) ? nil : $0
                }
                if actual == nil {
                    actual = byGID[value.gallery.gid]?.first(where: { !consumed.contains($0) })
                    reasons.append(actual == nil ? .missingDirectory : .directoryNameMismatch)
                }
                if let actual { consumed.insert(actual) }

                var actualCount: Int?
                if let actual {
                    do {
                        actualCount = try await smbStorage.integrityOriginalCount(
                            profileID: profileID,
                            directoryName: actual
                        )
                        if let expectedCount = manifests.expectedPages,
                           actualCount != expectedCount {
                            reasons.append(.originalCountMismatch)
                        }
                    } catch {
                        reasons.append(.unreadableDirectory)
                    }
                }
                if !reasons.isEmpty {
                    try appendIssue(scanID: scanID, issue: NASIntegrityIssue(
                        gid: value.gallery.gid,
                        gallery: value.gallery,
                        expectedEntry: true,
                        expectedDirectory: value.directoryName,
                        actualDirectory: actual,
                        expectedOriginalCount: manifests.expectedPages,
                        actualOriginalCount: actualCount,
                        reasons: reasons
                    ))
                }
                try mutateSnapshot(scanID: scanID) { $0.checkedGalleryCount += 1 }
            }

            for directory in nasDirectories where !consumed.contains(directory) {
                try Task.checkCancellation()
                guard let gid = Self.galleryID(from: directory) else { continue }
                let actualCount = try? await smbStorage.integrityOriginalCount(
                    profileID: profileID,
                    directoryName: directory
                )
                var reasons: [NASIntegrityIssueReason] = [.extraDirectory]
                if actualCount == nil { reasons.append(.unreadableDirectory) }
                try appendIssue(scanID: scanID, issue: NASIntegrityIssue(
                    gid: gid,
                    gallery: downloadByID[gid]?.gallery,
                    expectedEntry: false,
                    actualDirectory: directory,
                    actualOriginalCount: actualCount,
                    reasons: reasons
                ))
            }

            try mutateSnapshot(scanID: scanID) {
                $0.state = .completed
                $0.errorMessage = nil
            }
        } catch is CancellationError {
            markCancelledIfNeeded(scanID: scanID)
        } catch let error as AppError where error == .cancelled {
            markCancelledIfNeeded(scanID: scanID)
        } catch {
            guard var snapshot = storedSnapshot, snapshot.id == scanID else { return }
            snapshot.state = .failed
            snapshot.errorMessage = Self.message(for: error)
            snapshot.updatedAt = Date()
            storedSnapshot = snapshot
            try? persist()
            publish()
        }
    }

    private func localManifestState(
        gallery: Gallery,
        directoryName: String,
        profileID: String
    ) -> (pageIsValid: Bool, storageIsValid: Bool, expectedPages: Int?) {
        guard let directory = try? localGalleryDirectory(directoryName) else {
            return (false, false, nil)
        }
        let pageURLs = [
            directory.appendingPathComponent("metadata/gallery.ehviewer"),
            directory.appendingPathComponent("gallery.ehviewer"),
            directory.appendingPathComponent(".ehviewer")
        ]
        let pageInfo = pageURLs.lazy.compactMap { url -> SpiderInfo? in
            guard let value = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return try? SpiderInfo(serialized: value)
        }.first
        let expectedToken = gallery.token
        let pageIsValid = pageInfo?.gid == gallery.gid
            && expectedToken?.isEmpty == false
            && pageInfo?.token == expectedToken
            && (pageInfo?.pages ?? 0) > 0

        let storageURLs = [
            directory.appendingPathComponent("metadata/.storage.json"),
            directory.appendingPathComponent(".storage.json")
        ]
        let storageManifest = storageURLs.lazy.compactMap { url -> GalleryStorageBindingManifest? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(GalleryStorageBindingManifest.self, from: data)
        }.first
        let storageIsValid = storageManifest?.version == GalleryStorageBindingManifest.currentVersion
            && storageManifest?.storageType == DownloadDirectoryBinding.smbStorageType
            && storageManifest?.profileID == profileID
        return (pageIsValid, storageIsValid, pageIsValid ? pageInfo?.pages : nil)
    }

    private func moveRemoteDirectoriesToTrash(_ issue: NASIntegrityIssue) async throws {
        guard let profileID = storedSnapshot?.profileID else { throw AppError.file(.notFound) }
        var names: [String] = []
        if let actual = issue.actualDirectory { names.append(actual) }
        if let expected = issue.expectedDirectory, !names.contains(expected) { names.append(expected) }
        for name in names {
            try await smbStorage.moveIntegrityGalleryToTrash(
                profileID: profileID,
                directoryName: name,
                galleryID: issue.gid
            )
        }
    }

    private func queueOrMoveRemoteDirectoriesToTrash(_ issue: NASIntegrityIssue) async throws {
        guard let deletionQueue else {
            try await moveRemoteDirectoriesToTrash(issue)
            return
        }
        guard let profileID = storedSnapshot?.profileID else { throw AppError.file(.notFound) }
        var names: [String] = []
        if let actual = issue.actualDirectory { names.append(actual) }
        if let expected = issue.expectedDirectory, !names.contains(expected) { names.append(expected) }
        try await deletionQueue.enqueue(names.map {
            NASDeletionRequest(
                galleryID: issue.gid,
                title: issue.gallery?.title,
                profileID: profileID,
                directoryName: $0
            )
        })
    }

    private func actionableIssue(id: UUID) throws -> NASIntegrityIssue {
        guard let issue = storedSnapshot?.issues.first(where: { $0.id == id }),
              issue.isActionable else { throw AppError.file(.conflict) }
        return issue
    }

    private func appendIssue(scanID: UUID, issue: NASIntegrityIssue) throws {
        try mutateSnapshot(scanID: scanID) { $0.issues.append(issue) }
    }

    private func mutateSnapshot(
        scanID: UUID,
        mutation: (inout NASIntegritySnapshot) -> Void
    ) throws {
        guard var snapshot = storedSnapshot, snapshot.id == scanID else {
            throw CancellationError()
        }
        mutation(&snapshot)
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try persist()
        publish()
    }

    private func updateIssue(
        id: UUID,
        status: NASIntegrityIssueStatus,
        error: String?
    ) throws {
        guard var snapshot = storedSnapshot,
              let index = snapshot.issues.firstIndex(where: { $0.id == id }) else {
            throw AppError.file(.notFound)
        }
        snapshot.issues[index].status = status
        snapshot.issues[index].repairError = error
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try persist()
        publish()
    }

    private func markCancelledIfNeeded(scanID: UUID) {
        guard var snapshot = storedSnapshot,
              snapshot.id == scanID,
              snapshot.state == .running else { return }
        snapshot.state = .cancelled
        snapshot.errorMessage = "检测已停止，已保留部分结果"
        snapshot.updatedAt = Date()
        storedSnapshot = snapshot
        try? persist()
        publish()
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
                storedSnapshot?.state = .cancelled
                storedSnapshot?.errorMessage = "应用曾在检测期间退出，已保留部分报告；可重新检测"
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

    private func localGalleryDirectory(_ directoryName: String) throws -> URL {
        let safeName = try validatedDirectoryName(directoryName)
        return localDownloadRoot.appendingPathComponent(safeName, isDirectory: true)
    }

    private func validatedDirectoryName(_ value: String) throws -> String {
        let normalized = try SMBPath.validated(value, allowsEmpty: false)
        guard !normalized.contains("/") else { throw AppError.file(.invalidFormat) }
        return normalized
    }

    private func publish() {
        for observer in observers.values { observer.yield(storedSnapshot) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers.removeValue(forKey: identifier)
    }

    private static func galleryID(from directoryName: String) -> Int64? {
        let prefix = directoryName.split(separator: "-", maxSplits: 1).first.map(String.init)
            ?? directoryName
        guard let gid = Int64(prefix), gid >= 0 else { return nil }
        return gid
    }

    private static func message(for error: any Error) -> String {
        guard let error = error as? AppError else {
            return error is CancellationError ? "操作已取消" : "NAS 完整性操作失败"
        }
        return switch error {
        case .authentication: "SMB 或 EH 身份验证失败"
        case .network(.offline): "网络或 NAS 当前离线"
        case .network(.timeout): "网络或 NAS 响应超时"
        case .network(.connectionLost): "NAS 连接已中断"
        case .permission: "没有读取或修改目标目录的权限"
        case .storageFull: "目标存储空间不足"
        case .file(.notFound): "画廊目录、配置或本地记录不存在"
        case .file(.notReadable): "无法读取画廊目录或 manifest"
        case .file(.notWritable): "无法保存报告或修复结果"
        case .file(.corrupt), .file(.invalidFormat): "画廊 manifest 或下载记录无效"
        case .cancelled: "操作已取消"
        default: "NAS 完整性操作失败，请检查存储和网络状态"
        }
    }
}
