import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct BackgroundTransferJob: Codable, Equatable, Sendable {
    public let galleryID: Int64
    /// Physical gallery folder captured when the system-owned task is created.
    /// Optional for task descriptions written by older builds.
    public let directoryName: String?
    public let pageIndex: Int
    public let attempt: Int
    public let sourceURL: URL
    public let permitsRedirect: Bool

    public init(
        galleryID: Int64,
        directoryName: String? = nil,
        pageIndex: Int,
        attempt: Int,
        sourceURL: URL,
        permitsRedirect: Bool
    ) {
        self.galleryID = galleryID
        self.directoryName = directoryName
        self.pageIndex = pageIndex
        self.attempt = attempt
        self.sourceURL = sourceURL
        self.permitsRedirect = permitsRedirect
    }
}

public struct BackgroundTransferTask: Equatable, Sendable {
    public let taskIdentifier: Int
    public let job: BackgroundTransferJob

    public init(taskIdentifier: Int, job: BackgroundTransferJob) {
        self.taskIdentifier = taskIdentifier
        self.job = job
    }
}

public struct BackgroundTransferResponse: Equatable, Sendable {
    public let statusCode: Int?
    public let finalURL: URL?
    public let mimeType: String?
    public let expectedByteCount: Int64?

    public init(
        statusCode: Int?,
        finalURL: URL?,
        mimeType: String?,
        expectedByteCount: Int64?
    ) {
        self.statusCode = statusCode
        self.finalURL = finalURL
        self.mimeType = mimeType
        self.expectedByteCount = expectedByteCount.flatMap { $0 > 0 ? $0 : nil }
    }
}

public enum BackgroundTransferEvent: Sendable {
    case progress(
        taskIdentifier: Int,
        job: BackgroundTransferJob,
        receivedBytes: Int64,
        expectedBytes: Int64?
    )
    case completed(
        taskIdentifier: Int,
        job: BackgroundTransferJob,
        stagedFileURL: URL,
        response: BackgroundTransferResponse
    )
    case failed(
        taskIdentifier: Int,
        job: BackgroundTransferJob,
        resumeData: Data?,
        errorCode: Int
    )
}

public protocol BackgroundPageTransport: Sendable {
    func events() async -> AsyncStream<BackgroundTransferEvent>
    func existingTasks() async -> [BackgroundTransferTask]
    func start(
        request: URLRequest,
        job: BackgroundTransferJob,
        resumeData: Data?
    ) async -> Int
    func pause(taskIdentifier: Int) async -> Data?
    func cancel(taskIdentifier: Int) async
}

/// Bridges the system's background-session relaunch callback to the URLSession delegate without
/// making AppShell own transport internals.
public enum BackgroundDownloadSessionBridge {
    public static func registerCompletionHandler(
        for identifier: String,
        handler: @escaping @Sendable () -> Void
    ) {
        CompletionHandlerRegistry.shared.register(identifier: identifier, handler: handler)
    }

    static func completeEvents(for identifier: String) {
        CompletionHandlerRegistry.shared.complete(identifier: identifier)
    }
}

private final class CompletionHandlerRegistry: @unchecked Sendable {
    static let shared = CompletionHandlerRegistry()

    private let lock = NSLock()
    private var handlers: [String: @Sendable () -> Void] = [:]

    func register(identifier: String, handler: @escaping @Sendable () -> Void) {
        lock.withLock { handlers[identifier] = handler }
    }

    func complete(identifier: String) {
        let handler = lock.withLock { handlers.removeValue(forKey: identifier) }
        guard let handler else { return }
        DispatchQueue.main.async { handler() }
    }
}

/// Background URLSession transport used by the gallery coordinator. Delegate callbacks are
/// serialized, and temporary download files are copied before Foundation invalidates their URLs.
public final class URLSessionBackgroundPageTransport: NSObject, BackgroundPageTransport,
    URLSessionDownloadDelegate, @unchecked Sendable {
    public static let defaultSessionIdentifier = "org.ehviewer.ios.gallery-downloads"

    private let sessionIdentifier: String?
    private let stagingRoot: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private let eventStream: AsyncStream<BackgroundTransferEvent>
    private let eventContinuation: AsyncStream<BackgroundTransferEvent>.Continuation
    private var stagedFiles: [Int: URL] = [:]
    private var stagingErrors: Set<Int> = []
    private var session: URLSession!

    public convenience init(
        identifier: String = defaultSessionIdentifier,
        stagingRoot: URL,
        fileManager: FileManager = .default
    ) {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.waitsForConnectivity = true
        configuration.allowsCellularAccess = true
        configuration.httpMaximumConnectionsPerHost = 7
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        self.init(
            configuration: configuration,
            stagingRoot: stagingRoot,
            fileManager: fileManager
        )
    }

    public init(
        configuration: URLSessionConfiguration,
        stagingRoot: URL,
        fileManager: FileManager = .default
    ) {
        let (stream, continuation) = AsyncStream<BackgroundTransferEvent>.makeStream()
        eventStream = stream
        eventContinuation = continuation
        sessionIdentifier = configuration.identifier
        self.stagingRoot = stagingRoot.standardizedFileURL
        self.fileManager = fileManager
        super.init()

        try? fileManager.createDirectory(at: self.stagingRoot, withIntermediateDirectories: true)
        let delegateQueue = OperationQueue()
        delegateQueue.name = "org.ehviewer.ios.gallery-downloads.delegate"
        delegateQueue.maxConcurrentOperationCount = 1
        session = URLSession(
            configuration: configuration,
            delegate: self,
            delegateQueue: delegateQueue
        )
    }

    deinit {
        eventContinuation.finish()
    }

    public func events() async -> AsyncStream<BackgroundTransferEvent> {
        eventStream
    }

    public func existingTasks() async -> [BackgroundTransferTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                continuation.resume(returning: tasks.compactMap { task in
                    guard let job = Self.decodeJob(task.taskDescription) else { return nil }
                    return BackgroundTransferTask(
                        taskIdentifier: task.taskIdentifier,
                        job: job
                    )
                })
            }
        }
    }

    public func start(
        request: URLRequest,
        job: BackgroundTransferJob,
        resumeData: Data?
    ) async -> Int {
        let task: URLSessionDownloadTask
        if let resumeData, !resumeData.isEmpty {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            task = session.downloadTask(with: request)
        }
        task.taskDescription = Self.encodeJob(job)
        let identifier = task.taskIdentifier
        task.resume()
        return identifier
    }

    public func pause(taskIdentifier: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                guard let task = tasks.first(where: { $0.taskIdentifier == taskIdentifier })
                    as? URLSessionDownloadTask else {
                    continuation.resume(returning: nil)
                    return
                }
                task.cancel { resumeData in
                    continuation.resume(returning: resumeData)
                }
            }
        }
    }

    public func cancel(taskIdentifier: Int) async {
        await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                tasks.first(where: { $0.taskIdentifier == taskIdentifier })?.cancel()
                continuation.resume()
            }
        }
    }

    public func urlSession(
        _: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let job = Self.decodeJob(downloadTask.taskDescription) else { return }
        eventContinuation.yield(.progress(
            taskIdentifier: downloadTask.taskIdentifier,
            job: job,
            receivedBytes: totalBytesWritten,
            expectedBytes: totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        ))
    }

    public func urlSession(
        _: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskIdentifier = downloadTask.taskIdentifier
        let stagedURL = stagingRoot.appendingPathComponent(
            "task-\(taskIdentifier)-\(UUID().uuidString).download",
            isDirectory: false
        )
        do {
            try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            try fileManager.copyItem(at: location, to: stagedURL)
            lock.withLock { stagedFiles[taskIdentifier] = stagedURL }
        } catch {
            _ = lock.withLock { stagingErrors.insert(taskIdentifier) }
        }
    }

    public func urlSession(
        _: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
    ) {
        guard let job = Self.decodeJob(task.taskDescription) else { return }
        let taskIdentifier = task.taskIdentifier
        let staged = lock.withLock { stagedFiles.removeValue(forKey: taskIdentifier) }
        let stagingFailed = lock.withLock { stagingErrors.remove(taskIdentifier) != nil }

        if error == nil, !stagingFailed, let staged {
            let response = task.response as? HTTPURLResponse
            eventContinuation.yield(.completed(
                taskIdentifier: taskIdentifier,
                job: job,
                stagedFileURL: staged,
                response: BackgroundTransferResponse(
                    statusCode: response?.statusCode,
                    finalURL: response?.url,
                    mimeType: response?.mimeType,
                    expectedByteCount: response?.expectedContentLength
                )
            ))
            return
        }

        if let staged { try? fileManager.removeItem(at: staged) }
        let nsError = error as NSError?
        let resumeData = nsError?.userInfo["NSURLSessionDownloadTaskResumeData"] as? Data
            ?? nsError?.userInfo["NSURLSessionResumeData"] as? Data
        eventContinuation.yield(.failed(
            taskIdentifier: taskIdentifier,
            job: job,
            resumeData: resumeData,
            errorCode: stagingFailed ? NSFileWriteUnknownError : (nsError?.code ?? -1)
        ))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        guard let sessionIdentifier else { return }
        BackgroundDownloadSessionBridge.completeEvents(for: sessionIdentifier)
    }

    private static func encodeJob(_ job: BackgroundTransferJob) -> String? {
        guard let data = try? JSONEncoder().encode(job) else { return nil }
        return data.base64EncodedString()
    }

    private static func decodeJob(_ value: String?) -> BackgroundTransferJob? {
        guard let value,
              let data = Data(base64Encoded: value) else { return nil }
        return try? JSONDecoder().decode(BackgroundTransferJob.self, from: data)
    }
}
