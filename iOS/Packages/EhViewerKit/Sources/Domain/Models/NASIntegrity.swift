import Foundation

public enum NASIntegrityScanState: String, Codable, Sendable {
    case running
    case completed
    case failed
    case cancelled
}

public enum NASIntegrityIssueReason: String, Codable, CaseIterable, Sendable {
    case missingDirectory
    case directoryNameMismatch
    case originalCountMismatch
    case invalidPageManifest
    case invalidStorageManifest
    case extraDirectory
    case unreadableDirectory
}

public enum NASIntegrityIssueStatus: String, Codable, Sendable {
    case open
    case checkingEH
    case redownloading
    case repairFailed
    case resolved
    case skipped
    case deleteFailed
}

/// Android-compatible per-gallery source binding manifest stored beside `.ehviewer` metadata.
public struct GalleryStorageBindingManifest: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var storageType: String
    public var profileID: String?

    enum CodingKeys: String, CodingKey {
        case version
        case storageType
        case profileID = "profileId"
    }

    public init(
        version: Int = currentVersion,
        storageType: String,
        profileID: String? = nil
    ) {
        self.version = version
        self.storageType = storageType
        self.profileID = profileID
    }
}

public struct NASIntegrityIssue: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var gid: Int64
    public var gallery: Gallery?
    public var expectedEntry: Bool
    public var expectedDirectory: String?
    public var actualDirectory: String?
    public var expectedOriginalCount: Int?
    public var actualOriginalCount: Int?
    public var reasons: [NASIntegrityIssueReason]
    public var status: NASIntegrityIssueStatus
    public var repairError: String?

    public init(
        id: UUID = UUID(),
        gid: Int64,
        gallery: Gallery? = nil,
        expectedEntry: Bool,
        expectedDirectory: String? = nil,
        actualDirectory: String? = nil,
        expectedOriginalCount: Int? = nil,
        actualOriginalCount: Int? = nil,
        reasons: [NASIntegrityIssueReason],
        status: NASIntegrityIssueStatus = .open,
        repairError: String? = nil
    ) {
        self.id = id
        self.gid = gid
        self.gallery = gallery
        self.expectedEntry = expectedEntry
        self.expectedDirectory = expectedDirectory
        self.actualDirectory = actualDirectory
        self.expectedOriginalCount = expectedOriginalCount
        self.actualOriginalCount = actualOriginalCount
        self.reasons = Array(Set(reasons)).sorted { $0.rawValue < $1.rawValue }
        self.status = status
        self.repairError = repairError
    }

    public var isActionable: Bool {
        status == .open || status == .repairFailed || status == .deleteFailed
    }
}

public struct NASIntegritySnapshot: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var profileID: String
    public var state: NASIntegrityScanState
    public var expectedGalleryCount: Int
    public var nasGalleryCount: Int
    public var checkedGalleryCount: Int
    public var issues: [NASIntegrityIssue]
    public var errorMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        profileID: String,
        state: NASIntegrityScanState,
        expectedGalleryCount: Int = 0,
        nasGalleryCount: Int = 0,
        checkedGalleryCount: Int = 0,
        issues: [NASIntegrityIssue] = [],
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.profileID = profileID
        self.state = state
        self.expectedGalleryCount = max(0, expectedGalleryCount)
        self.nasGalleryCount = max(0, nasGalleryCount)
        self.checkedGalleryCount = max(0, checkedGalleryCount)
        self.issues = issues
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var fractionCompleted: Double {
        guard expectedGalleryCount > 0 else { return state == .completed ? 1 : 0 }
        return min(1, max(0, Double(checkedGalleryCount) / Double(expectedGalleryCount)))
    }

    public var unresolvedIssueCount: Int {
        issues.lazy.filter {
            $0.status != .resolved && $0.status != .skipped
        }.count
    }
}
