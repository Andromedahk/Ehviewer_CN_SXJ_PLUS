import Foundation

public struct NASDeletionRequest: Equatable, Sendable {
    public var galleryID: Int64
    public var title: String?
    public var profileID: String
    public var directoryName: String

    public init(
        galleryID: Int64,
        title: String? = nil,
        profileID: String,
        directoryName: String
    ) {
        self.galleryID = galleryID
        self.title = title
        self.profileID = profileID
        self.directoryName = directoryName
    }
}

public struct NASDeletionTask: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var galleryID: Int64
    public var title: String?
    public var profileID: String
    public var directoryName: String
    public var createdAt: Date
    public var attempts: Int
    public var lastAttemptAt: Date?
    public var nextAttemptAt: Date?
    public var lastError: String?

    public init(
        id: UUID = UUID(),
        galleryID: Int64,
        title: String? = nil,
        profileID: String,
        directoryName: String,
        createdAt: Date = Date(),
        attempts: Int = 0,
        lastAttemptAt: Date? = nil,
        nextAttemptAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.id = id
        self.galleryID = galleryID
        self.title = title
        self.profileID = profileID
        self.directoryName = directoryName
        self.createdAt = createdAt
        self.attempts = max(0, attempts)
        self.lastAttemptAt = lastAttemptAt
        self.nextAttemptAt = nextAttemptAt
        self.lastError = lastError
    }
}

public struct NASDeletionQueueSnapshot: Equatable, Sendable {
    public var tasks: [NASDeletionTask]
    public var isProcessing: Bool
    public var updatedAt: Date

    public init(
        tasks: [NASDeletionTask] = [],
        isProcessing: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.tasks = tasks
        self.isProcessing = isProcessing
        self.updatedAt = updatedAt
    }

    public var pendingCount: Int { tasks.count }
}
