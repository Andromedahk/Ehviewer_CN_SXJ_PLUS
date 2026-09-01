import Foundation

public enum LocalGalleryArchiveTaskState: String, Codable, Sendable {
    case running
    case paused
    case failed
    case completed
    case cancelled
}

public enum LocalGalleryArchiveGalleryState: String, Codable, Sendable {
    case pending
    case archiving
    case failed
    case completed
    case skipped
}

/// Progress for one local download. A partially written ZIP is deliberately not a checkpoint:
/// resuming rebuilds only this gallery while already committed galleries remain complete.
public struct LocalGalleryArchiveGallerySnapshot: Codable, Equatable, Identifiable, Sendable {
    public var gid: Int64
    public var title: String
    public var directoryName: String
    public var archiveFileName: String
    public var state: LocalGalleryArchiveGalleryState
    public var totalFiles: Int
    public var archivedFiles: Int
    public var totalBytes: Int64
    public var archivedBytes: Int64
    public var currentFile: String?
    public var errorMessage: String?

    public var id: Int64 { gid }

    public init(
        gid: Int64,
        title: String,
        directoryName: String,
        archiveFileName: String,
        state: LocalGalleryArchiveGalleryState = .pending,
        totalFiles: Int = 0,
        archivedFiles: Int = 0,
        totalBytes: Int64 = 0,
        archivedBytes: Int64 = 0,
        currentFile: String? = nil,
        errorMessage: String? = nil
    ) {
        self.gid = gid
        self.title = title
        self.directoryName = directoryName
        self.archiveFileName = archiveFileName
        self.state = state
        self.totalFiles = max(0, totalFiles)
        self.archivedFiles = max(0, archivedFiles)
        self.totalBytes = max(0, totalBytes)
        self.archivedBytes = max(0, archivedBytes)
        self.currentFile = currentFile
        self.errorMessage = errorMessage
    }
}

public struct LocalGalleryArchiveSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var state: LocalGalleryArchiveTaskState
    public var galleries: [LocalGalleryArchiveGallerySnapshot]
    public var currentGalleryID: Int64?
    public var destinationDirectoryName: String
    public var availableCapacity: Int64?
    public var requiredCapacity: Int64?
    public var errorMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        state: LocalGalleryArchiveTaskState,
        galleries: [LocalGalleryArchiveGallerySnapshot],
        currentGalleryID: Int64? = nil,
        destinationDirectoryName: String = "EhViewer Downloads/Gallery Archives",
        availableCapacity: Int64? = nil,
        requiredCapacity: Int64? = nil,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.state = state
        self.galleries = galleries
        self.currentGalleryID = currentGalleryID
        self.destinationDirectoryName = destinationDirectoryName
        self.availableCapacity = availableCapacity.map { max(0, $0) }
        self.requiredCapacity = requiredCapacity.map { max(0, $0) }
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
        galleries.reduce(0) { $0 + max(0, $1.totalFiles) }
    }

    public var archivedFileCount: Int {
        galleries.reduce(0) { $0 + min(max(0, $1.archivedFiles), max(0, $1.totalFiles)) }
    }

    public var totalByteCount: Int64 {
        galleries.reduce(0) { $0 + max(0, $1.totalBytes) }
    }

    public var archivedByteCount: Int64 {
        galleries.reduce(0) { $0 + min(max(0, $1.archivedBytes), max(0, $1.totalBytes)) }
    }

    public var fractionCompleted: Double {
        if totalByteCount > 0 {
            let processedBytes = galleries.reduce(Int64(0)) { result, gallery in
                result + (gallery.state == .skipped
                    ? max(0, gallery.totalBytes)
                    : min(max(0, gallery.archivedBytes), max(0, gallery.totalBytes)))
            }
            return min(1, max(0, Double(processedBytes) / Double(totalByteCount)))
        }
        guard !galleries.isEmpty else { return state == .completed ? 1 : 0 }
        return min(1, max(0, Double(processedGalleryCount) / Double(galleries.count)))
    }
}
