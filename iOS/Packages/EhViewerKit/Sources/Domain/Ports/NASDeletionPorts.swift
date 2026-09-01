import Foundation

public protocol NASDeletionQueueing: Sendable {
    func restoreAfterLaunch() async
    func snapshot() async -> NASDeletionQueueSnapshot
    func updates() async -> AsyncStream<NASDeletionQueueSnapshot>
    /// Persists the entire batch before returning. Remote I/O happens asynchronously afterwards.
    func enqueue(_ requests: [NASDeletionRequest]) async throws
    func retryNow() async
    func performBackgroundMaintenance() async -> Bool
    func suspend() async
}

public extension NASDeletionQueueing {
    func enqueue(_ request: NASDeletionRequest) async throws {
        try await enqueue([request])
    }
}
