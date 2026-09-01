public enum AuthenticationFailure: String, Equatable, Sendable {
    case required
    case invalidCredentials
    case expired
    case siteUnavailable
}

public enum PermissionFailure: String, Equatable, Sendable {
    case localNetwork
    case photoLibrary
    case fileAccess
    case keychain
}

public enum NetworkFailure: String, Equatable, Sendable {
    case offline
    case timeout
    case connectionLost
    case badResponse
    case rateLimited
    case unauthorized
}

public enum FileFailure: String, Equatable, Sendable {
    case notFound
    case notReadable
    case notWritable
    case invalidFormat
    case corrupt
    case emptyArchive
    case encryptedArchive
    case conflict
}

public enum DatabaseFailure: String, Equatable, Sendable {
    case unavailable
    case migrationFailed
    case corrupt
    case constraintViolation
}

public enum UnsupportedCapability: String, Equatable, Sendable {
    case archiveFormat
    case proxyMode
    case backgroundExecution
    case remoteStorage
    case hentaiAtHomeClient
}

/// Cross-module failures exposed by the Domain layer.
///
/// Infrastructure modules map platform errors into these stable cases. The type intentionally
/// does not retain `NSError`, response bodies, credentials, or user file URLs.
public enum AppError: Error, Equatable, Sendable {
    case cancelled
    case authentication(AuthenticationFailure)
    case permission(PermissionFailure)
    case network(NetworkFailure)
    case quotaExceeded
    case remoteProtocolChanged
    case file(FileFailure)
    case storageFull
    case database(DatabaseFailure)
    case unsupported(UnsupportedCapability)
    case partialFailure(completed: Int, failed: Int)
}
