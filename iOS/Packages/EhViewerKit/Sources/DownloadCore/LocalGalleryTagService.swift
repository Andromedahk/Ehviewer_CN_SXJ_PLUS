import Domain
import Foundation

public actor LocalGalleryTagService: DownloadTagSynchronizing, LocalTagMaintenanceControlling {
    private static let batchSize = 25
    private static let burstSize = 4

    private let logger: any AppLogger
    private let repository: any LocalGalleryTagRepository
    private let downloadRepository: any DownloadRepository
    private let metadataRepository: any GalleryTagMetadataRepository
    private let fileStore: GalleryDownloadFileStore
    private let scheduleBackgroundWork: @Sendable () -> Void
    private let burstDelay: Duration

    private var workerTask: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<LocalTagUpdateSnapshot?>.Continuation] = [:]

    public init(
        logger: any AppLogger = NoopLogger(),
        repository: any LocalGalleryTagRepository,
        downloadRepository: any DownloadRepository,
        metadataRepository: any GalleryTagMetadataRepository,
        rootURL: URL,
        scheduleBackgroundWork: @escaping @Sendable () -> Void = {},
        burstDelay: Duration = .seconds(5)
    ) throws {
        self.logger = logger
        self.repository = repository
        self.downloadRepository = downloadRepository
        self.metadataRepository = metadataRepository
        fileStore = try GalleryDownloadFileStore(rootURL: rootURL)
        self.scheduleBackgroundWork = scheduleBackgroundWork
        self.burstDelay = burstDelay
    }

    public func saveTags(for gallery: Gallery, groups: [GalleryTagGroup]) async {
        var tags = LocalGalleryTag.from(gallery: gallery, groups: groups)
        if tags.isEmpty,
           let stored = try? await repository.localTags(gid: gallery.gid) {
            tags = LocalGalleryTag.normalized(stored)
        }
        guard !tags.isEmpty else { return }
        do {
            try await persist(gid: gallery.gid, tags: tags)
        } catch {
            logger.warning("Unable to persist local gallery tags", metadata: [
                "gid": String(gallery.gid)
            ])
        }
    }

    public func snapshot() async -> LocalTagUpdateSnapshot? {
        try? await repository.localTagUpdateSnapshot()
    }

    public func updates() async -> AsyncStream<LocalTagUpdateSnapshot?> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<LocalTagUpdateSnapshot?>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(try? await repository.localTagUpdateSnapshot())
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    public func prepareIndex() async {
        do {
            if workerTask == nil,
               (try await repository.localTagUpdateSnapshot())?.state == .running {
                // A process termination can leave a running checkpoint behind. Expose it as
                // resumable instead of showing a worker that no longer exists.
                try await repository.setLocalTagUpdateState(.paused, errorMessage: nil)
                try await repository.setLocalTagUpdateCurrentGID(nil)
                await publishCurrent()
            }
            try await repository.rebuildLocalTagIndex()
            for download in try await downloadRepository.downloads(state: nil, label: nil) {
                guard !(try await repository.hasLocalTags(gid: download.gid)),
                      let snapshot = try await fileStore.loadLocalTagSnapshot(gid: download.gid),
                      !snapshot.tags.isEmpty else { continue }
                try await repository.replaceLocalTags(
                    gid: download.gid,
                    tags: snapshot.tags.map(\.qualified),
                    updatedAt: snapshot.updatedAt
                )
            }
        } catch {
            logger.warning("Unable to rebuild the local tag index")
        }
    }

    public func start(mode: LocalTagUpdateMode) async throws {
        workerTask?.cancel()
        workerTask = nil
        await prepareIndex()
        let downloads = try await downloadRepository.downloads(state: nil, label: nil)
        let created = try await repository.createLocalTagUpdate(mode: mode, downloads: downloads)
        await publish(created)
        guard created.total > 0 else {
            try await repository.setLocalTagUpdateState(.completed, errorMessage: nil)
            await publishCurrent()
            return
        }
        try await resume()
    }

    public func resume() async throws {
        guard let task = try await repository.localTagUpdateSnapshot(),
              task.state != .completed,
              task.state != .terminated else { return }
        try await repository.setLocalTagUpdateState(.running, errorMessage: nil)
        await publishCurrent()
        scheduleBackgroundWork()
        guard workerTask == nil else { return }
        workerTask = Task { [weak self] in
            await self?.runWorker()
        }
    }

    public func pause() async {
        workerTask?.cancel()
        workerTask = nil
        try? await repository.setLocalTagUpdateState(.paused, errorMessage: nil)
        try? await repository.setLocalTagUpdateCurrentGID(nil)
        await publishCurrent()
    }

    public func terminate() async {
        workerTask?.cancel()
        workerTask = nil
        try? await repository.setLocalTagUpdateState(.terminated, errorMessage: nil)
        try? await repository.setLocalTagUpdateCurrentGID(nil)
        await publishCurrent()
    }

    /// Used by BGProcessingTask; unfinished work remains checkpointed when the task expires.
    public func performBackgroundMaintenance() async -> Bool {
        do {
            try await resume()
            while let workerTask {
                await workerTask.value
            }
            return (try await repository.localTagUpdateSnapshot())?.state == .completed
        } catch {
            return false
        }
    }

    private func runWorker() async {
        var requestsInBurst = 0
        do {
            while !Task.isCancelled {
                guard (try await repository.localTagUpdateSnapshot())?.state == .running else {
                    workerTask = nil
                    return
                }
                let items = try await repository.nextLocalTagUpdateItems(limit: Self.batchSize)
                guard !items.isEmpty else {
                    try await repository.setLocalTagUpdateCurrentGID(nil)
                    try await repository.setLocalTagUpdateState(.completed, errorMessage: nil)
                    workerTask = nil
                    await publishCurrent()
                    return
                }

                try await repository.setLocalTagUpdateCurrentGID(items[0].gid)
                await publishCurrent()
                let requests = items.compactMap { item -> GalleryTagMetadataRequest? in
                    guard let token = item.token?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !token.isEmpty else { return nil }
                    return GalleryTagMetadataRequest(gid: item.gid, token: token)
                }
                let results = requests.isEmpty
                    ? []
                    : try await metadataRepository.fetchGalleryTagMetadata(requests)
                let byGID = Dictionary(uniqueKeysWithValues: results.map { ($0.gid, $0) })

                for item in items {
                    try Task.checkCancellation()
                    let result = byGID[item.gid]
                    let errorMessage: String?
                    if item.token?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                        errorMessage = "missing gallery token"
                    } else if let message = result?.errorMessage {
                        errorMessage = message
                    } else if result == nil {
                        errorMessage = "No metadata returned for this gallery"
                    } else if result?.tags.isEmpty == true {
                        errorMessage = "Gallery API returned no tags"
                    } else {
                        errorMessage = nil
                    }

                    if let errorMessage {
                        try await persistStatus(gid: item.gid, prompt: errorMessage)
                    } else {
                        try await persist(
                            gid: item.gid,
                            tags: LocalGalleryTag.normalized(result?.tags ?? [])
                        )
                    }
                    try await repository.completeLocalTagUpdateItem(
                        item,
                        statusTagged: errorMessage != nil
                    )
                    await publishCurrent()
                }

                if !requests.isEmpty {
                    requestsInBurst += 1
                    if requestsInBurst >= Self.burstSize {
                        try await Task.sleep(for: burstDelay)
                        requestsInBurst = 0
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            workerTask = nil
            let message = String(describing: error)
            try? await repository.setLocalTagUpdateState(.failed, errorMessage: message)
            try? await repository.setLocalTagUpdateCurrentGID(nil)
            await publishCurrent()
        }
    }

    private func persist(gid: Int64, tags: [LocalGalleryTag]) async throws {
        guard gid >= 0, !tags.isEmpty else { throw AppError.file(.invalidFormat) }
        let timestamp = Self.nowMilliseconds()
        let snapshot = LocalGalleryTagSnapshot(gid: gid, updatedAt: timestamp, tags: tags)
        try await fileStore.saveLocalTagSnapshot(snapshot)
        try await repository.replaceLocalTags(
            gid: gid,
            tags: tags.map(\.qualified),
            updatedAt: timestamp
        )
    }

    private func persistStatus(gid: Int64, prompt: String) async throws {
        var tags = try await repository.localTags(gid: gid)
            .filter { !$0.hasPrefix("status:") }
        let compact = prompt
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let message = compact.isEmpty ? "unknown response" : compact
        let identifier = Self.javaHashHex(message.lowercased())
        tags.append("status:\(String(message.prefix(160))) [\(identifier)]")
        try await persist(gid: gid, tags: LocalGalleryTag.normalized(tags))
    }

    private func publishCurrent() async {
        await publish(try? await repository.localTagUpdateSnapshot())
    }

    private func publish(_ snapshot: LocalTagUpdateSnapshot?) async {
        for observer in observers.values { observer.yield(snapshot) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers.removeValue(forKey: identifier)
    }

    private static func nowMilliseconds() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }

    private static func javaHashHex(_ value: String) -> String {
        var hash: Int32 = 0
        for unit in value.utf16 {
            hash = hash &* 31 &+ Int32(unit)
        }
        return String(UInt32(bitPattern: hash), radix: 16)
    }
}
