import Domain
import Foundation

public enum ReaderPageLoadPhase: String, Equatable, Sendable {
    case checkingCache
    case requestingToken
    case resolvingImage
    case downloading
    case saving
}

public enum ReaderPageState: Equatable, Sendable {
    case idle
    case loading(phase: ReaderPageLoadPhase, progress: ReaderDownloadProgress?)
    case ready(ReaderPageContent)
    case failed(error: AppError, attemptCount: Int)
    case cancelled
}

public struct ReaderSessionSnapshot: Equatable, Sendable {
    public let galleryID: Int64
    public let pageCount: Int
    public let currentPage: Int
    public let states: [ReaderPageState]

    public init(galleryID: Int64, pageCount: Int, currentPage: Int, states: [ReaderPageState]) {
        self.galleryID = galleryID
        self.pageCount = pageCount
        self.currentPage = currentPage
        self.states = states
    }
}

public struct ReaderSessionConfiguration: Equatable, Sendable {
    public let prefetchPageCount: Int
    public let prefetchBehindCount: Int
    public let tokenRequestAttempts: Int
    public let pageRequestAttempts: Int
    public let prefersOriginalImage: Bool
    public let synchronizesDownloadsWhileReading: Bool

    public init(
        prefetchPageCount: Int = 2,
        prefetchBehindCount: Int = 1,
        tokenRequestAttempts: Int = 2,
        pageRequestAttempts: Int = 2,
        prefersOriginalImage: Bool = false,
        synchronizesDownloadsWhileReading: Bool = false
    ) {
        self.prefetchPageCount = min(max(0, prefetchPageCount), 100)
        self.prefetchBehindCount = min(max(0, prefetchBehindCount), 10)
        self.tokenRequestAttempts = min(max(1, tokenRequestAttempts), 5)
        self.pageRequestAttempts = min(max(1, pageRequestAttempts), 5)
        self.prefersOriginalImage = prefersOriginalImage
        self.synchronizesDownloadsWhileReading = synchronizesDownloadsWhileReading
    }
}

/// Actor-isolated equivalent of SpiderQueen plus the read-facing parts of SpiderDen.
///
/// Each page has one in-flight task and a monotonically increasing generation. Cancellation or a
/// forced retry invalidates the old generation, so a late network callback cannot overwrite the
/// newer page state.
public actor ReaderSession {
    private enum TaskPurpose {
        case user
        case prefetch
    }

    public let gallery: Gallery

    private let network: any ReaderPageNetwork
    private let pageStore: any ReaderPageStore
    private let progressStore: any ReaderProgressStore
    private let downloadSynchronizer: (any ReaderDownloadSynchronizing)?
    private let configuration: ReaderSessionConfiguration

    private var progress: SpiderInfo
    private var states: [ReaderPageState]
    private var currentPage = 0
    private var previousCurrentPage: Int?
    private var showKey: String?
    private var started = false
    private var closed = false
    private var startTask: Task<Void, Error>?
    private var pageTasks: [Int: Task<Void, Never>] = [:]
    private var pageTaskPurposes: [Int: TaskPurpose] = [:]
    private var pageGenerations: [Int: Int] = [:]
    private var pageAttemptCounts: [Int: Int] = [:]
    private var tokenTasks: [Int: Task<ReaderTokenPage, Error>] = [:]
    private var prefetchTask: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<ReaderSessionSnapshot>.Continuation] = [:]

    public init(
        gallery: Gallery,
        network: any ReaderPageNetwork,
        pageStore: any ReaderPageStore,
        progressStore: any ReaderProgressStore,
        downloadSynchronizer: (any ReaderDownloadSynchronizing)? = nil,
        configuration: ReaderSessionConfiguration = ReaderSessionConfiguration()
    ) {
        self.gallery = gallery
        self.network = network
        self.pageStore = pageStore
        self.progressStore = progressStore
        self.downloadSynchronizer = downloadSynchronizer
        self.configuration = configuration
        progress = SpiderInfo(gid: gallery.gid, token: gallery.token)
        progress.pages = gallery.pages
        states = gallery.pages > 0 ? Array(repeating: .idle, count: gallery.pages) : []
    }

    public func start() async throws -> ReaderSessionSnapshot {
        guard !closed else { throw AppError.cancelled }
        if started { return snapshotValue() }

        if let startTask {
            try await startTask.value
            return snapshotValue()
        }

        let task = Task { [weak self] in
            guard let self else { throw AppError.cancelled }
            try await self.bootstrap()
        }
        startTask = task
        do {
            try await task.value
            startTask = nil
            return snapshotValue()
        } catch {
            startTask = nil
            throw map(error)
        }
    }

    public func snapshot() -> ReaderSessionSnapshot {
        snapshotValue()
    }

    public func state(for index: Int) throws -> ReaderPageState {
        guard states.indices.contains(index) else { throw AppError.file(.notFound) }
        return states[index]
    }

    public func updates() -> AsyncStream<ReaderSessionSnapshot> {
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<ReaderSessionSnapshot>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(snapshotValue())
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    @discardableResult
    public func requestPage(_ index: Int) async throws -> ReaderPageState {
        _ = try await start()
        try validate(index)

        if case .ready = states[index] {
            return states[index]
        }
        if case .failed = states[index] {
            return states[index]
        }

        let task: Task<Void, Never>
        if let existing = pageTasks[index] {
            pageTaskPurposes[index] = .user
            task = existing
        } else {
            task = enqueuePage(index, force: false, purpose: .user)
        }
        await task.value
        return states[index]
    }

    @discardableResult
    public func retryPage(_ index: Int) async throws -> ReaderPageState {
        _ = try await start()
        try validate(index)
        cancelPage(index, publishes: false)
        try? await pageStore.removePage(gallery: gallery, index: index)
        if progress.pageTokens[index] == SpiderInfo.tokenFailed {
            progress.pageTokens.removeValue(forKey: index)
        }
        states[index] = .idle
        publish()
        let task = enqueuePage(index, force: true, purpose: .user)
        await task.value
        return states[index]
    }

    public func cancelPage(_ index: Int) {
        guard states.indices.contains(index) else { return }
        cancelPage(index, publishes: true)
    }

    /// Saves progress immediately and reprioritizes the current page and directional prefetch.
    public func currentPageChanged(to index: Int) async throws {
        _ = try await start()
        try validate(index)

        previousCurrentPage = currentPage
        currentPage = index
        progress.startPage = index
        publish()
        try await progressStore.saveProgress(progress, gallery: gallery)
        await downloadSynchronizer?.updateReadingProgress(progress, gallery: gallery)

        if pageTasks[index] != nil {
            pageTaskPurposes[index] = .user
        } else if case .ready = states[index] {
            // No work needed.
        } else {
            _ = enqueuePage(index, force: false, purpose: .user)
        }
        schedulePrefetch(around: index)
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        startTask?.cancel()
        startTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        for task in pageTasks.values { task.cancel() }
        for task in tokenTasks.values { task.cancel() }
        pageTasks.removeAll()
        pageTaskPurposes.removeAll()
        tokenTasks.removeAll()
        try? await progressStore.saveProgress(progress, gallery: gallery)
        await downloadSynchronizer?.updateReadingProgress(progress, gallery: gallery)
        await downloadSynchronizer?.readerSessionDidClose(gallery: gallery)
        for continuation in observers.values { continuation.finish() }
        observers.removeAll()
    }

    private func bootstrap() async throws {
        try Task.checkCancellation()
        if let restored = try? await progressStore.loadProgress(gallery: gallery),
           isValid(restored) {
            progress = restored
            currentPage = min(max(0, restored.startPage), restored.pages - 1)
            states = Array(repeating: .idle, count: restored.pages)
        } else if let restored = await downloadSynchronizer?.loadReadingProgress(gallery: gallery),
                  isValid(restored) {
            progress = restored
            currentPage = min(max(0, restored.startPage), restored.pages - 1)
            states = Array(repeating: .idle, count: restored.pages)
            try? await progressStore.saveProgress(restored, gallery: gallery)
        } else {
            _ = try await token(for: 0)
        }
        guard progress.pages > 0 else { throw AppError.remoteProtocolChanged }
        if states.count != progress.pages {
            states = Array(repeating: .idle, count: progress.pages)
        }
        currentPage = min(max(0, currentPage), progress.pages - 1)
        started = true
        await downloadSynchronizer?.updateReadingProgress(progress, gallery: gallery)
        publish()
    }

    private func enqueuePage(
        _ index: Int,
        force: Bool,
        purpose: TaskPurpose
    ) -> Task<Void, Never> {
        if let task = pageTasks[index] {
            if purpose == .user { pageTaskPurposes[index] = .user }
            return task
        }
        let generation = (pageGenerations[index] ?? 0) + 1
        pageGenerations[index] = generation
        let priority: TaskPriority = purpose == .user ? .userInitiated : .utility
        let task = Task(priority: priority) { [weak self] in
            guard let self else { return }
            await self.performPageLoad(index: index, generation: generation, force: force)
        }
        pageTasks[index] = task
        pageTaskPurposes[index] = purpose
        return task
    }

    private func performPageLoad(index: Int, generation: Int, force: Bool) async {
        do {
            try Task.checkCancellation()
            try transition(index, generation: generation, to: .loading(phase: .checkingCache, progress: nil))

            if !force,
               let cached = try? await pageStore.loadPage(gallery: gallery, index: index) {
                if Self.isLikelyImage(cached.data) {
                    let content = await synchronize(cached, index: index)
                    try transition(index, generation: generation, to: .ready(content))
                    finishPageTask(index, generation: generation)
                    return
                }
                try? await pageStore.removePage(gallery: gallery, index: index)
            }

            if let downloadSynchronizer {
                let linked = try? await downloadSynchronizer.pageForReading(
                    gallery: gallery,
                    index: index,
                    synchronizeIfMissing: configuration.synchronizesDownloadsWhileReading
                )
                if let linked, Self.isLikelyImage(linked.data) {
                    try transition(index, generation: generation, to: .ready(linked))
                    finishPageTask(index, generation: generation)
                    return
                }
            }

            var forceHTML = force
            var lastError: Error = AppError.network(.badResponse)
            for _ in 0..<configuration.pageRequestAttempts {
                do {
                    try Task.checkCancellation()
                    try transition(index, generation: generation, to: .loading(phase: .requestingToken, progress: nil))
                    let pageToken = try await token(for: index)
                    let previousToken = index > 0 ? try? await token(for: index - 1) : nil

                    try transition(index, generation: generation, to: .loading(phase: .resolvingImage, progress: nil))
                    let resolved = try await network.resolvePage(
                        gallery: gallery,
                        index: index,
                        pageToken: pageToken,
                        previousPageToken: previousToken,
                        showKey: showKey,
                        forceHTML: forceHTML,
                        prefersOriginal: configuration.prefersOriginalImage
                    )
                    if let refreshedShowKey = resolved.showKey {
                        showKey = refreshedShowKey
                    }

                    try transition(index, generation: generation, to: .loading(phase: .downloading, progress: nil))
                    let payload = try await network.downloadPage(resolved) { [weak self] downloadProgress in
                        await self?.receive(downloadProgress, for: index, generation: generation)
                    }
                    try Task.checkCancellation()
                    guard Self.isLikelyImage(payload.data) else {
                        throw ReaderPageNetworkError.invalidImageData
                    }

                    try transition(index, generation: generation, to: .loading(phase: .saving, progress: nil))
                    let content = try await pageStore.storePage(
                        gallery: gallery,
                        index: index,
                        payload: payload
                    )
                    try Task.checkCancellation()
                    let synchronized = await synchronize(content, index: index)
                    try transition(index, generation: generation, to: .ready(synchronized))
                    finishPageTask(index, generation: generation)
                    return
                } catch ReaderPageNetworkError.keyMismatch {
                    showKey = nil
                    forceHTML = true
                    lastError = ReaderPageNetworkError.keyMismatch
                } catch {
                    if error is CancellationError || (error as? AppError) == .cancelled {
                        throw CancellationError()
                    }
                    lastError = error
                    guard Self.shouldRetryPage(error) else { throw error }
                    forceHTML = true
                }
            }
            throw lastError
        } catch {
            guard pageGenerations[index] == generation else { return }
            await downloadSynchronizer?.readerPageLoadDidFail(gallery: gallery, index: index)
            if Task.isCancelled || error is CancellationError || closed {
                states[index] = .cancelled
            } else {
                let attemptCount = (pageAttemptCounts[index] ?? 0) + 1
                pageAttemptCounts[index] = attemptCount
                states[index] = .failed(error: map(error), attemptCount: attemptCount)
            }
            finishPageTask(index, generation: generation)
            publish()
        }
    }

    private func synchronize(_ content: ReaderPageContent, index: Int) async -> ReaderPageContent {
        guard let downloadSynchronizer else { return content }
        let payload = ReaderPagePayload(
            data: content.data,
            contentType: content.contentType,
            fileExtension: content.fileExtension
        )
        return (try? await downloadSynchronizer.storePageFromReader(
            gallery: gallery,
            index: index,
            payload: payload,
            synchronizeIfMissing: configuration.synchronizesDownloadsWhileReading
        )) ?? content
    }

    private func token(for index: Int) async throws -> String {
        if let token = progress.pageTokens[index], token != SpiderInfo.tokenFailed {
            return token
        }
        if progress.pageTokens[index] == SpiderInfo.tokenFailed {
            throw AppError.remoteProtocolChanged
        }

        let previewPage = progress.previewPerPage > 0 ? index / progress.previewPerPage : 0
        let task: Task<ReaderTokenPage, Error>
        if let existing = tokenTasks[previewPage] {
            task = existing
        } else {
            let network = self.network
            let gallery = self.gallery
            let attempts = configuration.tokenRequestAttempts
            task = Task {
                var lastError: Error = AppError.remoteProtocolChanged
                for _ in 0..<attempts {
                    try Task.checkCancellation()
                    do {
                        let page = try await network.fetchTokenPage(
                            gallery: gallery,
                            previewPage: previewPage
                        )
                        if page.pageCount > 0, !page.pageTokens.isEmpty { return page }
                        lastError = AppError.remoteProtocolChanged
                    } catch {
                        lastError = error
                    }
                }
                throw lastError
            }
            tokenTasks[previewPage] = task
        }

        do {
            let tokenPage = try await task.value
            tokenTasks[previewPage] = nil
            merge(tokenPage)
            if let token = progress.pageTokens[index], !token.isEmpty {
                try? await progressStore.saveProgress(progress, gallery: gallery)
                await downloadSynchronizer?.updateReadingProgress(progress, gallery: gallery)
                return token
            }
            let correctedPreviewPage = progress.previewPerPage > 0
                ? index / progress.previewPerPage
                : previewPage
            if correctedPreviewPage != previewPage {
                return try await token(for: index)
            }
            progress.pageTokens[index] = SpiderInfo.tokenFailed
            throw AppError.remoteProtocolChanged
        } catch {
            tokenTasks[previewPage] = nil
            if error is CancellationError || (error as? AppError) == .cancelled || closed {
                throw CancellationError()
            }
            progress.pageTokens[index] = SpiderInfo.tokenFailed
            throw error
        }
    }

    private func merge(_ tokenPage: ReaderTokenPage) {
        guard tokenPage.pageCount > 0 else { return }
        progress.pages = tokenPage.pageCount
        progress.previewPages = max(1, tokenPage.previewPageCount)
        progress.previewPerPage = max(1, tokenPage.previewPerPage)
        for (index, token) in tokenPage.pageTokens
            where index >= 0 && index < tokenPage.pageCount && !token.isEmpty {
            progress.pageTokens[index] = token
        }
        if states.count != tokenPage.pageCount {
            if states.count < tokenPage.pageCount {
                states.append(contentsOf: repeatElement(.idle, count: tokenPage.pageCount - states.count))
            } else {
                states.removeLast(states.count - tokenPage.pageCount)
            }
        }
    }

    private func receive(
        _ progress: ReaderDownloadProgress,
        for index: Int,
        generation: Int
    ) {
        guard pageGenerations[index] == generation, pageTasks[index] != nil else { return }
        states[index] = .loading(phase: .downloading, progress: progress)
        publish()
    }

    private func transition(
        _ index: Int,
        generation: Int,
        to state: ReaderPageState
    ) throws {
        try Task.checkCancellation()
        guard !closed, pageGenerations[index] == generation else {
            throw CancellationError()
        }
        states[index] = state
        publish()
    }

    private func cancelPage(_ index: Int, publishes: Bool) {
        pageTasks.removeValue(forKey: index)?.cancel()
        pageTaskPurposes.removeValue(forKey: index)
        pageGenerations[index] = (pageGenerations[index] ?? 0) + 1
        states[index] = .cancelled
        if publishes { publish() }
    }

    private func finishPageTask(_ index: Int, generation: Int) {
        guard pageGenerations[index] == generation else { return }
        pageTasks[index] = nil
        pageTaskPurposes[index] = nil
    }

    private func schedulePrefetch(around index: Int) {
        prefetchTask?.cancel()
        let direction = (previousCurrentPage.map { index < $0 } == true) ? -1 : 1
        var targets: [Int] = []
        if configuration.prefetchPageCount > 0 {
            for distance in 1...configuration.prefetchPageCount {
                let target = index + distance * direction
                if states.indices.contains(target) { targets.append(target) }
            }
        }
        if configuration.prefetchBehindCount > 0 {
            for distance in 1...configuration.prefetchBehindCount {
                let target = index - distance * direction
                if states.indices.contains(target) { targets.append(target) }
            }
        }
        let targetSet = Set(targets)
        for (page, purpose) in pageTaskPurposes
            where purpose == .prefetch && !targetSet.contains(page) {
            cancelPage(page, publishes: false)
        }
        publish()

        prefetchTask = Task(priority: .utility) { [weak self] in
            for target in targets {
                guard !Task.isCancelled, let self else { return }
                await self.prefetch(target)
            }
        }
    }

    private func prefetch(_ index: Int) async {
        guard !closed, states.indices.contains(index) else { return }
        if case .ready = states[index] { return }
        if case .failed = states[index] { return }
        let task = pageTasks[index] ?? enqueuePage(index, force: false, purpose: .prefetch)
        await task.value
    }

    private func validate(_ index: Int) throws {
        guard states.indices.contains(index) else { throw AppError.file(.notFound) }
    }

    private func isValid(_ restored: SpiderInfo) -> Bool {
        restored.gid == gallery.gid
            && restored.token == gallery.token
            && restored.pages > 0
    }

    private func snapshotValue() -> ReaderSessionSnapshot {
        ReaderSessionSnapshot(
            galleryID: gallery.gid,
            pageCount: states.count,
            currentPage: currentPage,
            states: states
        )
    }

    private func publish() {
        let value = snapshotValue()
        for continuation in observers.values { continuation.yield(value) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers.removeValue(forKey: identifier)
    }

    private func map(_ error: Error) -> AppError {
        if let error = error as? AppError { return error }
        if error is CancellationError { return .cancelled }
        guard let error = error as? ReaderPageNetworkError else {
            return .network(.badResponse)
        }
        return switch error {
        case .keyMismatch:
            .remoteProtocolChanged
        case .imageQuotaExceeded:
            .quotaExceeded
        case .invalidImageURL:
            .remoteProtocolChanged
        case .redirectedUnexpectedly:
            .network(.badResponse)
        case .invalidImageData:
            .file(.invalidFormat)
        }
    }

    private static func isLikelyImage(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 3, bytes[0...2] == [0xFF, 0xD8, 0xFF] { return true }
        if bytes.count >= 8, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            return true
        }
        if bytes.count >= 6,
           String(bytes: bytes[0..<6], encoding: .ascii)?.hasPrefix("GIF8") == true {
            return true
        }
        if bytes.count >= 12,
           String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP" {
            return true
        }
        if bytes.count >= 12,
           String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" {
            return true
        }
        return false
    }

    private static func shouldRetryPage(_ error: Error) -> Bool {
        if let networkError = error as? ReaderPageNetworkError {
            return switch networkError {
            case .keyMismatch, .redirectedUnexpectedly, .invalidImageData:
                true
            case .imageQuotaExceeded, .invalidImageURL:
                false
            }
        }
        guard let appError = error as? AppError else { return false }
        return switch appError {
        case .network(.offline), .network(.timeout), .network(.connectionLost),
             .network(.badResponse):
            true
        case .cancelled, .authentication, .permission, .network(.rateLimited),
             .network(.unauthorized), .quotaExceeded, .remoteProtocolChanged, .file,
             .storageFull, .database, .unsupported, .partialFailure:
            false
        }
    }
}
