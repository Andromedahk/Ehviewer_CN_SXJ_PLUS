import Foundation

/// Non-secret connection settings for one SMB share. Passwords are deliberately absent so this
/// value can be rendered and persisted without leaking credentials into UserDefaults or logs.
public struct SMBStorageProfile: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var host: String
    public var port: Int
    public var share: String
    public var basePath: String
    public var username: String
    public var domain: String
    public var requiresEncryption: Bool
    public var timeoutSeconds: Int

    public init(
        id: String = UUID().uuidString,
        name: String = "",
        host: String = "",
        port: Int = 445,
        share: String = "",
        basePath: String = "",
        username: String = "",
        domain: String = "",
        requiresEncryption: Bool = false,
        timeoutSeconds: Int = 30
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.share = share
        self.basePath = basePath
        self.username = username
        self.domain = domain
        self.requiresEncryption = requiresEncryption
        self.timeoutSeconds = timeoutSeconds
    }

    public var displayAddress: String {
        var address = "smb://\(host):\(port)/\(share)"
        if !basePath.isEmpty { address += "/\(basePath)" }
        return address
    }
}

public enum DownloadOriginalsStorageSelection: Codable, Equatable, Sendable {
    case local
    case smb(profileID: String)
}

/// Settings-facing SMB boundary. A nil password means "keep the existing Keychain value" when
/// editing a profile; a new profile must provide a value, which may be empty for guest shares.
public protocol SMBStorageManaging: Sendable {
    func smbProfiles() async -> [SMBStorageProfile]
    func selectedDownloadStorage() async -> DownloadOriginalsStorageSelection
    func saveAndTestSMBProfile(
        _ profile: SMBStorageProfile,
        password: String?
    ) async throws -> SMBStorageProfile
    func testSMBProfile(id: String) async throws
    func selectLocalDownloadStorage() async
    func selectSMBDownloadStorage(profileID: String) async throws
    func removeSMBProfile(id: String) async throws
}

public struct SMBDownloadCommitRequest: Equatable, Sendable {
    public var galleryID: Int64
    public var directoryName: String
    public var profileID: String
    public var localOriginalsDirectory: URL

    public init(
        galleryID: Int64,
        directoryName: String,
        profileID: String,
        localOriginalsDirectory: URL
    ) {
        self.galleryID = galleryID
        self.directoryName = directoryName
        self.profileID = profileID
        self.localOriginalsDirectory = localOriginalsDirectory
    }
}

/// DownloadCore-facing SMB boundary. Downloads remain in a persistent local staging directory
/// until `commitDownload` has atomically promoted the complete remote gallery.
public protocol SMBDownloadStorageBackend: Sendable {
    func selectedSMBProfileID() async -> String?
    func commitDownload(_ request: SMBDownloadCommitRequest) async throws
    func page(
        galleryID: Int64,
        directoryName: String,
        profileID: String,
        index: Int
    ) async throws -> ReaderPageContent?
    func deleteDownload(galleryID: Int64, directoryName: String, profileID: String) async throws
    func resumePendingCommits() async -> Bool
}
