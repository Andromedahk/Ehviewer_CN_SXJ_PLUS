import Foundation

public enum DownloadMaintenanceIssueKind: String, Codable, CaseIterable, Sendable {
    /// A queue checkpoint or readable gallery metadata exists, but the database row is gone.
    case missingDownloadItem
    /// A gallery directory exists without a matching download-list item.
    case redundantDirectory
    /// A download-list item points at a directory which no longer exists.
    case missingDirectory
    /// The persisted directory name no longer matches the directory carrying the gallery metadata.
    case directoryBindingMismatch
    /// The gallery metadata file exists but cannot be decoded safely.
    case invalidMetadata
    /// A completed item does not contain exactly the expected set of image pages.
    case inconsistentPageCount
    /// A transient database state survived without a resumable queue checkpoint.
    case interruptedDownload
}

public struct DownloadMaintenanceIssue: Identifiable, Codable, Equatable, Sendable {
    public var kind: DownloadMaintenanceIssueKind
    public var gid: Int64?
    public var directoryName: String?
    public var expectedPageCount: Int?
    public var actualPageCount: Int?
    public var byteCount: Int64
    public var detail: String

    public var id: String {
        [kind.rawValue, gid.map(String.init) ?? "-", directoryName ?? "-"]
            .joined(separator: ":")
    }

    public init(
        kind: DownloadMaintenanceIssueKind,
        gid: Int64? = nil,
        directoryName: String? = nil,
        expectedPageCount: Int? = nil,
        actualPageCount: Int? = nil,
        byteCount: Int64 = 0,
        detail: String
    ) {
        self.kind = kind
        self.gid = gid
        self.directoryName = directoryName
        self.expectedPageCount = expectedPageCount
        self.actualPageCount = actualPageCount
        self.byteCount = max(0, byteCount)
        self.detail = detail
    }
}

public struct DownloadMaintenanceReport: Codable, Equatable, Sendable {
    public var scannedAt: Date
    public var downloadCount: Int
    public var directoryCount: Int
    public var issues: [DownloadMaintenanceIssue]

    public init(
        scannedAt: Date = Date(),
        downloadCount: Int,
        directoryCount: Int,
        issues: [DownloadMaintenanceIssue]
    ) {
        self.scannedAt = scannedAt
        self.downloadCount = max(0, downloadCount)
        self.directoryCount = max(0, directoryCount)
        self.issues = issues
    }

    public func count(_ kind: DownloadMaintenanceIssueKind) -> Int {
        issues.lazy.filter { $0.kind == kind }.count
    }

    public var reclaimableByteCount: Int64 {
        issues.lazy
            .filter { $0.kind == .redundantDirectory }
            .reduce(0) { $0 + $1.byteCount }
    }
}

public enum DownloadMaintenanceAction: String, Codable, Sendable {
    case restoreMissingItems
    case cleanRedundantDirectories
    case repairInvalidDownloads
    case repairDirectoryBindings
}

public struct DownloadMaintenanceResult: Codable, Equatable, Sendable {
    public var action: DownloadMaintenanceAction
    public var changedCount: Int
    public var report: DownloadMaintenanceReport

    public init(
        action: DownloadMaintenanceAction,
        changedCount: Int,
        report: DownloadMaintenanceReport
    ) {
        self.action = action
        self.changedCount = max(0, changedCount)
        self.report = report
    }
}

public protocol DownloadMaintenanceRepository: Sendable {
    func maintenanceDownloads() async throws -> [DownloadInfo]
    func maintenanceDirectoryBindings() async throws -> [DownloadDirectoryBinding]
    func restoreDownload(
        _ download: DownloadInfo,
        directoryBinding: DownloadDirectoryBinding
    ) async throws
    func updateDownloadState(gid: Int64, state: DownloadState) async throws -> Bool
    func deleteMaintenanceDirectoryBinding(gid: Int64) async throws -> Bool
}

public protocol DownloadMaintenanceControlling: Sendable {
    func inspectDownloadStorage() async throws -> DownloadMaintenanceReport
    func restoreMissingDownloads() async throws -> DownloadMaintenanceResult
    func cleanRedundantDownloads() async throws -> DownloadMaintenanceResult
    func repairInvalidDownloads() async throws -> DownloadMaintenanceResult
    func repairDownloadDirectoryBindings() async throws -> DownloadMaintenanceResult
}
