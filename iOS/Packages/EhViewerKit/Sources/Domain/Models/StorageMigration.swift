import Foundation

public enum StorageMigrationDirection: String, Codable, CaseIterable, Sendable {
    case localToSMB
    case smbToLocal
}

public enum StorageMigrationTaskState: String, Codable, Sendable {
    case running
    case paused
    case failed
    case completed
    case cancelled
}

public enum StorageMigrationGalleryState: String, Codable, Sendable {
    case pending
    case copying
    case readyToSwitch
    case cleanup
    case completed
    case skipped
}

public struct StorageMigrationRequest: Codable, Equatable, Sendable {
    public var direction: StorageMigrationDirection
    public var smbProfileID: String
    public var automaticallySkipsInvalidGalleries: Bool

    public init(
        direction: StorageMigrationDirection,
        smbProfileID: String,
        automaticallySkipsInvalidGalleries: Bool = true
    ) {
        self.direction = direction
        self.smbProfileID = smbProfileID
        self.automaticallySkipsInvalidGalleries = automaticallySkipsInvalidGalleries
    }
}

public struct StorageMigrationGallerySnapshot: Codable, Equatable, Identifiable, Sendable {
    public var gid: Int64
    public var directoryName: String
    public var state: StorageMigrationGalleryState
    public var totalFiles: Int
    public var copiedFiles: Int
    public var totalBytes: Int64
    public var copiedBytes: Int64
    public var currentFile: String?
    public var message: String?

    public var id: Int64 { gid }

    public init(
        gid: Int64,
        directoryName: String,
        state: StorageMigrationGalleryState = .pending,
        totalFiles: Int = 0,
        copiedFiles: Int = 0,
        totalBytes: Int64 = 0,
        copiedBytes: Int64 = 0,
        currentFile: String? = nil,
        message: String? = nil
    ) {
        self.gid = gid
        self.directoryName = directoryName
        self.state = state
        self.totalFiles = max(0, totalFiles)
        self.copiedFiles = max(0, copiedFiles)
        self.totalBytes = max(0, totalBytes)
        self.copiedBytes = max(0, copiedBytes)
        self.currentFile = currentFile
        self.message = message
    }
}

public struct StorageMigrationSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var request: StorageMigrationRequest
    public var state: StorageMigrationTaskState
    public var galleries: [StorageMigrationGallerySnapshot]
    public var currentGalleryID: Int64?
    public var errorMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        request: StorageMigrationRequest,
        state: StorageMigrationTaskState,
        galleries: [StorageMigrationGallerySnapshot],
        currentGalleryID: Int64? = nil,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.request = request
        self.state = state
        self.galleries = galleries
        self.currentGalleryID = currentGalleryID
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var completedGalleryCount: Int {
        galleries.lazy.filter { $0.state == .completed }.count
    }

    public var skippedGalleryCount: Int {
        galleries.lazy.filter { $0.state == .skipped }.count
    }

    public var processedGalleryCount: Int {
        completedGalleryCount + skippedGalleryCount
    }

    public var totalFileCount: Int {
        galleries.reduce(0) { $0 + $1.totalFiles }
    }

    public var copiedFileCount: Int {
        galleries.reduce(0) { $0 + min($1.copiedFiles, $1.totalFiles) }
    }

    public var totalByteCount: Int64 {
        galleries.reduce(0) { $0 + max(0, $1.totalBytes) }
    }

    public var copiedByteCount: Int64 {
        galleries.reduce(0) { $0 + min(max(0, $1.copiedBytes), max(0, $1.totalBytes)) }
    }

    public var fractionCompleted: Double {
        if totalByteCount > 0 {
            return min(1, max(0, Double(copiedByteCount) / Double(totalByteCount)))
        }
        guard !galleries.isEmpty else { return state == .completed ? 1 : 0 }
        return min(1, max(0, Double(processedGalleryCount) / Double(galleries.count)))
    }

    public var failedGalleryID: Int64? {
        guard state == .failed else { return nil }
        return currentGalleryID
    }
}
