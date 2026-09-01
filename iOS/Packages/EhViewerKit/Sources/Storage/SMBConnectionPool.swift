import AMSMB2
import Domain
import Foundation

protocol SMBClientSession: Sendable {
    func echo() async throws
    func disconnect() async
    func list(path: String, recursive: Bool) async throws -> [SMBResourceEntry]
    func listDirectories(path: String) async throws -> [String]
    func descriptor(path: String) async throws -> SMBResourceEntry?
    func itemKind(path: String) async throws -> SMBItemKind?
    func read(path: String, range: GalleryResourceReadRange?) async throws -> Data
    func createDirectory(path: String) async throws
    func removeItem(path: String) async throws
    func moveItem(from sourcePath: String, to destinationPath: String) async throws
    func write(_ data: Data, path: String) async throws
    func upload(localURL: URL, path: String) async throws
}

enum SMBItemKind: Equatable, Sendable {
    case file
    case directory
}

protocol SMBClientSessionFactory: Sendable {
    func makeSession(profile: SMBStorageProfile, password: String) async throws
        -> any SMBClientSession
}

struct AMSMB2SessionFactory: SMBClientSessionFactory {
    func makeSession(profile: SMBStorageProfile, password: String) async throws
        -> any SMBClientSession {
        try await AMSMB2ClientSession(profile: profile, password: password)
    }
}

actor AMSMB2ClientSession: SMBClientSession {
    private let manager: SMB2Manager
    private let share: String
    private let encrypted: Bool

    init(profile: SMBStorageProfile, password: String) async throws {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = profile.host
        components.port = profile.port
        guard let url = components.url,
              let manager = SMB2Manager(
                url: url,
                domain: profile.domain,
                credential: URLCredential(
                    user: profile.username,
                    password: password,
                    persistence: .forSession
                )
              ) else {
            throw AppError.file(.invalidFormat)
        }
        manager.timeout = TimeInterval(profile.timeoutSeconds)
        self.manager = manager
        share = profile.share
        encrypted = profile.requiresEncryption
        do {
            try await manager.connectShare(name: profile.share, encrypted: profile.requiresEncryption)
        } catch {
            throw SMBErrorMapper.map(error)
        }
    }

    func echo() async throws {
        do {
            try await manager.connectShare(name: share, encrypted: encrypted)
            try await manager.echo()
        } catch {
            throw SMBErrorMapper.map(error)
        }
    }

    func disconnect() async {
        try? await manager.disconnectShare(gracefully: true)
    }

    func list(path: String, recursive: Bool) async throws -> [SMBResourceEntry] {
        do {
            let attributes = try await manager.contentsOfDirectory(
                atPath: Self.wirePath(path),
                recursive: recursive
            )
            let root = Self.normalized(path)
            return attributes.compactMap { values in
                let resourceType = values[.fileResourceTypeKey] as? URLFileResourceType
                let isRegular = values[.isRegularFileKey] as? Bool
                guard resourceType == .regular || isRegular == true else { return nil }
                guard let name = values[.nameKey] as? String, !name.isEmpty else { return nil }
                let reportedPath = (values[.pathKey] as? String).map(Self.normalized)
                let completePath = reportedPath.flatMap { $0.isEmpty ? nil : $0 }
                    ?? Self.join(root, name)
                let relativePath: String
                if root.isEmpty {
                    relativePath = completePath
                } else if completePath == root {
                    relativePath = name
                } else if completePath.hasPrefix(root + "/") {
                    relativePath = String(completePath.dropFirst(root.count + 1))
                } else {
                    relativePath = name
                }
                guard (try? GalleryResourcePath(relativePath)) != nil else { return nil }
                return SMBResourceEntry(
                    relativePath: relativePath,
                    byteCount: Self.int64(values[.fileSizeKey]),
                    modifiedAt: values[.contentModificationDateKey] as? Date
                )
            }
        } catch {
            throw SMBErrorMapper.map(error)
        }
    }

    func listDirectories(path: String) async throws -> [String] {
        do {
            let attributes = try await manager.contentsOfDirectory(
                atPath: Self.wirePath(path),
                recursive: false
            )
            return attributes.compactMap { values in
                let resourceType = values[.fileResourceTypeKey] as? URLFileResourceType
                let isDirectory = values[.isDirectoryKey] as? Bool
                guard resourceType == .directory || isDirectory == true,
                      let name = values[.nameKey] as? String,
                      !name.isEmpty,
                      !name.contains("/") && !name.contains("\\"),
                      (try? GalleryResourcePath(name)) != nil else { return nil }
                return name
            }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } catch {
            throw SMBErrorMapper.map(error)
        }
    }

    func descriptor(path: String) async throws -> SMBResourceEntry? {
        do {
            let values = try await manager.attributesOfItem(atPath: Self.wirePath(path))
            let resourceType = values[.fileResourceTypeKey] as? URLFileResourceType
            let isRegular = values[.isRegularFileKey] as? Bool
            guard resourceType == .regular || isRegular == true else { return nil }
            return SMBResourceEntry(
                relativePath: Self.normalized(path),
                byteCount: Self.int64(values[.fileSizeKey]),
                modifiedAt: values[.contentModificationDateKey] as? Date
            )
        } catch {
            let mapped = SMBErrorMapper.map(error)
            if mapped == .file(.notFound) { return nil }
            throw mapped
        }
    }

    func itemKind(path: String) async throws -> SMBItemKind? {
        do {
            let values = try await manager.attributesOfItem(atPath: Self.wirePath(path))
            if (values[.isDirectoryKey] as? Bool) == true
                || (values[.fileResourceTypeKey] as? URLFileResourceType) == .directory {
                return .directory
            }
            if (values[.isRegularFileKey] as? Bool) == true
                || (values[.fileResourceTypeKey] as? URLFileResourceType) == .regular {
                return .file
            }
            return nil
        } catch {
            let mapped = SMBErrorMapper.map(error)
            if mapped == .file(.notFound) { return nil }
            throw mapped
        }
    }

    func read(path: String, range: GalleryResourceReadRange?) async throws -> Data {
        let cancellation = SMBCancellationFlag()
        do {
            return try await withTaskCancellationHandler {
                if let range {
                    let lower = UInt64(range.offset)
                    let upper = lower.addingReportingOverflow(UInt64(range.length))
                    guard !upper.overflow else { throw AppError.file(.invalidFormat) }
                    return try await manager.contents(
                        atPath: Self.wirePath(path),
                        range: lower..<upper.partialValue,
                        progress: { _, _ in !cancellation.isCancelled }
                    )
                }
                return try await manager.contents(
                    atPath: Self.wirePath(path),
                    progress: { _, _ in !cancellation.isCancelled }
                )
            } onCancel: {
                cancellation.cancel()
            }
        } catch {
            throw SMBErrorMapper.map(error, cancellation: cancellation.isCancelled)
        }
    }

    func createDirectory(path: String) async throws {
        do {
            try await manager.createDirectory(atPath: Self.wirePath(path))
        } catch {
            throw SMBErrorMapper.map(error)
        }
    }

    func removeItem(path: String) async throws {
        do {
            try await manager.removeItem(atPath: Self.wirePath(path))
        } catch {
            throw SMBErrorMapper.map(error)
        }
    }

    func moveItem(from sourcePath: String, to destinationPath: String) async throws {
        do {
            try await manager.moveItem(
                atPath: Self.wirePath(sourcePath),
                toPath: Self.wirePath(destinationPath)
            )
        } catch {
            throw SMBErrorMapper.map(error)
        }
    }

    func write(_ data: Data, path: String) async throws {
        let cancellation = SMBCancellationFlag()
        do {
            try await withTaskCancellationHandler {
                try await manager.write(
                    data: data,
                    toPath: Self.wirePath(path),
                    progress: { _ in !cancellation.isCancelled }
                )
            } onCancel: {
                cancellation.cancel()
            }
        } catch {
            throw SMBErrorMapper.map(error, cancellation: cancellation.isCancelled)
        }
    }

    func upload(localURL: URL, path: String) async throws {
        let cancellation = SMBCancellationFlag()
        do {
            try await withTaskCancellationHandler {
                try await manager.uploadItem(
                    at: localURL,
                    toPath: Self.wirePath(path),
                    progress: { _ in !cancellation.isCancelled }
                )
            } onCancel: {
                cancellation.cancel()
            }
        } catch {
            throw SMBErrorMapper.map(error, cancellation: cancellation.isCancelled)
        }
    }

    private static func wirePath(_ path: String) -> String {
        normalized(path).replacingOccurrences(of: "/", with: "\\")
    }

    private static func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .joined(separator: "/")
    }

    private static func join(_ left: String, _ right: String) -> String {
        left.isEmpty ? normalized(right) : "\(left)/\(normalized(right))"
    }

    private static func int64(_ value: Any?) -> Int64 {
        if let number = value as? NSNumber { return number.int64Value }
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        return 0
    }
}

actor SMBConnectionPool {
    private let profileStore: SMBProfileStore
    private let factory: any SMBClientSessionFactory
    private let idleTimeout: TimeInterval
    private var slots: [String: SMBConnectionSlot] = [:]

    init(
        profileStore: SMBProfileStore,
        factory: any SMBClientSessionFactory = AMSMB2SessionFactory(),
        idleTimeout: TimeInterval = 120
    ) {
        self.profileStore = profileStore
        self.factory = factory
        self.idleTimeout = max(15, idleTimeout)
    }

    func withSession<T: Sendable>(
        profileID: String,
        retryReadOnlyOperation: Bool = false,
        _ operation: @escaping @Sendable (any SMBClientSession) async throws -> T
    ) async throws -> T {
        await pruneIdleConnections()
        let slot: SMBConnectionSlot
        if let existing = slots[profileID] {
            slot = existing
        } else {
            let created = SMBConnectionSlot(
                profileID: profileID,
                profileStore: profileStore,
                factory: factory
            )
            slots[profileID] = created
            slot = created
        }
        return try await slot.perform(
            retryReadOnlyOperation: retryReadOnlyOperation,
            operation
        )
    }

    func withTemporarySession<T: Sendable>(
        profile: SMBStorageProfile,
        password: String,
        _ operation: @escaping @Sendable (any SMBClientSession) async throws -> T
    ) async throws -> T {
        let session = try await factory.makeSession(profile: profile, password: password)
        defer { Task { await session.disconnect() } }
        return try await operation(session)
    }

    func invalidate(profileID: String) async {
        guard let slot = slots.removeValue(forKey: profileID) else { return }
        await slot.invalidate()
    }

    func invalidateAll() async {
        let values = slots.values
        slots.removeAll()
        for slot in values { await slot.invalidate() }
    }

    private func pruneIdleConnections() async {
        let cutoff = Date().addingTimeInterval(-idleTimeout)
        for (id, slot) in slots where await slot.lastUseDate() < cutoff {
            slots.removeValue(forKey: id)
            await slot.invalidate()
        }
    }
}

private actor SMBConnectionSlot {
    private let profileID: String
    private let profileStore: SMBProfileStore
    private let factory: any SMBClientSessionFactory
    private var session: (any SMBClientSession)?
    private var profileFingerprint: SMBStorageProfile?
    private var lastUsedAt = Date()

    init(
        profileID: String,
        profileStore: SMBProfileStore,
        factory: any SMBClientSessionFactory
    ) {
        self.profileID = profileID
        self.profileStore = profileStore
        self.factory = factory
    }

    func perform<T: Sendable>(
        retryReadOnlyOperation: Bool,
        _ operation: @escaping @Sendable (any SMBClientSession) async throws -> T
    ) async throws -> T {
        lastUsedAt = Date()
        let active = try await connectedSession()
        do {
            return try await operation(active)
        } catch {
            let mapped = SMBErrorMapper.map(error)
            guard retryReadOnlyOperation, SMBErrorMapper.isReconnectable(mapped) else {
                throw mapped
            }
            await invalidate()
            try Task.checkCancellation()
            return try await operation(try await connectedSession())
        }
    }

    func invalidate() async {
        let current = session
        session = nil
        profileFingerprint = nil
        await current?.disconnect()
    }

    func lastUseDate() -> Date { lastUsedAt }

    private func connectedSession() async throws -> any SMBClientSession {
        guard let profile = await profileStore.profile(id: profileID) else {
            throw AppError.file(.notFound)
        }
        if profileFingerprint != profile {
            await invalidate()
        }
        if let session {
            do {
                try await session.echo()
                lastUsedAt = Date()
                return session
            } catch {
                await invalidate()
            }
        }
        let password = try await profileStore.password(profileID: profileID)
        let created = try await factory.makeSession(profile: profile, password: password)
        session = created
        profileFingerprint = profile
        lastUsedAt = Date()
        return created
    }
}

private final class SMBCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isCancelled: Bool {
        lock.withLock { value }
    }

    func cancel() {
        lock.withLock { value = true }
    }
}

enum SMBErrorMapper {
    static func map(_ error: any Error, cancellation: Bool = false) -> AppError {
        if cancellation || error is CancellationError { return .cancelled }
        if let error = error as? AppError { return error }
        if let error = error as? POSIXError {
            switch error.code {
            case .ECANCELED: return .cancelled
            case .EACCES, .EPERM: return .permission(.fileAccess)
            case .ENOENT: return .file(.notFound)
            case .EEXIST: return .file(.conflict)
            case .ENOSPC, .EDQUOT: return .storageFull
            case .ETIMEDOUT: return .network(.timeout)
            case .ENETDOWN, .ENETUNREACH, .EHOSTUNREACH: return .network(.offline)
            case .ECONNRESET, .ECONNABORTED, .ENOTCONN, .EPIPE: return .network(.connectionLost)
            case .EROFS: return .file(.notWritable)
            default: return .network(.badResponse)
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: nsError.code) {
            case .timedOut: return .network(.timeout)
            case .notConnectedToInternet, .networkConnectionLost: return .network(.offline)
            case .cancelled: return .cancelled
            default: return .network(.badResponse)
            }
        }
        return .network(.badResponse)
    }

    static func isReconnectable(_ error: AppError) -> Bool {
        switch error {
        case .network(.offline), .network(.timeout), .network(.connectionLost), .network(.badResponse):
            true
        default:
            false
        }
    }
}
