import Domain
import Foundation
import ReaderCore

public struct ReaderJumpRequest: Equatable, Sendable {
    public let page: Int
    public let revision: Int

    public init(page: Int, revision: Int) {
        self.page = page
        self.revision = revision
    }
}

@MainActor
public final class ReaderViewModel: ObservableObject {
    @Published public private(set) var snapshot: ReaderSessionSnapshot?
    @Published public private(set) var visiblePage = 0
    @Published public private(set) var jumpRequest = ReaderJumpRequest(page: 0, revision: 0)
    @Published public private(set) var error: AppError?

    private let session: ReaderSession
    private let explicitInitialPage: Int?
    private let progressSink: (@Sendable (Int) async -> Void)?
    private var observationTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?
    private var pageTasks: [Int: Task<Void, Never>] = [:]
    private var hasStarted = false

    public init(
        session: ReaderSession,
        configuration _: ReaderConfiguration,
        initialPage: Int?,
        progressSink: (@Sendable (Int) async -> Void)? = nil
    ) {
        self.session = session
        explicitInitialPage = initialPage
        self.progressSink = progressSink
    }

    deinit {
        observationTask?.cancel()
        progressTask?.cancel()
        for task in pageTasks.values { task.cancel() }
    }

    public func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        do {
            let started = try await session.start()
            snapshot = started
            let updates = await session.updates()
            observationTask = Task { [weak self] in
                for await value in updates {
                    guard !Task.isCancelled else { return }
                    self?.snapshot = value
                }
            }

            // `startPosition` is the visual anchor inside a zoomed page. Gallery page restoration
            // always comes from the explicit preview route or ReaderSession progress.
            let proposed = explicitInitialPage ?? started.currentPage
            let page = ReaderViewportPolicy.clampedPage(proposed, pageCount: started.pageCount)
            visiblePage = page
            jumpRequest = ReaderJumpRequest(page: page, revision: jumpRequest.revision + 1)
            try await session.currentPageChanged(to: page)
            await progressSink?(page)
            requestPage(page)
        } catch {
            let mapped = Self.map(error)
            if mapped != .cancelled { self.error = mapped }
        }
    }

    public func requestPage(_ page: Int) {
        guard let snapshot, snapshot.states.indices.contains(page), pageTasks[page] == nil else {
            return
        }
        switch snapshot.states[page] {
        case .ready, .loading, .failed:
            return
        case .idle, .cancelled:
            break
        }
        pageTasks[page] = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.session.requestPage(page)
            self.pageTasks[page] = nil
        }
    }

    public func retryPage(_ page: Int) {
        guard pageTasks[page] == nil else { return }
        pageTasks[page] = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.session.retryPage(page)
            self.pageTasks[page] = nil
        }
    }

    public func cancelPage(_ page: Int) {
        pageTasks.removeValue(forKey: page)?.cancel()
        Task { await session.cancelPage(page) }
    }

    public func visiblePageChanged(to proposedPage: Int) {
        guard let snapshot else { return }
        let page = ReaderViewportPolicy.clampedPage(proposedPage, pageCount: snapshot.pageCount)
        guard page != visiblePage else { return }
        visiblePage = page
        scheduleProgressUpdate(page)
    }

    public func jump(to proposedPage: Int) {
        guard let snapshot else { return }
        let page = ReaderViewportPolicy.clampedPage(proposedPage, pageCount: snapshot.pageCount)
        visiblePage = page
        jumpRequest = ReaderJumpRequest(page: page, revision: jumpRequest.revision + 1)
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.session.currentPageChanged(to: page)
                await self.progressSink?(page)
                self.requestPage(page)
            } catch {
                let mapped = Self.map(error)
                if mapped != .cancelled { self.error = mapped }
            }
        }
    }

    public func stop() async {
        observationTask?.cancel()
        observationTask = nil
        progressTask?.cancel()
        progressTask = nil
        for task in pageTasks.values { task.cancel() }
        pageTasks.removeAll()
        await session.close()
    }

    private func scheduleProgressUpdate(_ page: Int) {
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                try await self.session.currentPageChanged(to: page)
                await self.progressSink?(page)
                self.requestPage(page)
            } catch {
                guard !Task.isCancelled, let self else { return }
                let mapped = Self.map(error)
                if mapped != .cancelled { self.error = mapped }
            }
        }
    }

    private nonisolated static func map(_ error: Error) -> AppError {
        if let error = error as? AppError { return error }
        if error is CancellationError { return .cancelled }
        return .network(.badResponse)
    }
}
