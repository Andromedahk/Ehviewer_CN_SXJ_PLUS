public enum PageAvailability: Sendable, Equatable {
    case unknown
    case remote
    case cached
    case unavailable
}

public struct DownloadIntent: Sendable, Equatable {
    public let resourceID: String
    public let priority: Int

    public init(resourceID: String, priority: Int = 0) {
        self.resourceID = resourceID
        self.priority = priority
    }
}

public protocol DownloadIntentSink: Sendable {
    func submit(_ intent: DownloadIntent) async throws
}
