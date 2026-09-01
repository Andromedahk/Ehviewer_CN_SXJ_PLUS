import Foundation

public protocol NASIntegrityControlling: Sendable {
    func restoreAfterLaunch() async
    func snapshot() async -> NASIntegritySnapshot?
    func updates() async -> AsyncStream<NASIntegritySnapshot?>
    func start(profileID: String) async throws
    func cancel() async
    func deleteIssue(id: UUID) async throws
    func redownloadIssue(id: UUID) async throws
    func skipIssue(id: UUID) async throws
}

/// Narrow DownloadCore boundary used by NAS repair without exposing its queue checkpoint types.
public protocol NASIntegrityDownloadRepairing: Sendable {
    func removeDownloadForNASIntegrity(gid: Int64) async throws
    func redownloadForNASIntegrity(gallery: Gallery, smbProfileID: String) async throws
}
