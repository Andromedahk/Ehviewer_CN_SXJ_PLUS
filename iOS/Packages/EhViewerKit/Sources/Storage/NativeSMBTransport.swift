import CryptoKit
import Domain
import Foundation

actor NativeSMBTransport: SMBMutableResourceTransport {
    private let profileID: String
    private let rootPath: String
    private let profileStore: SMBProfileStore
    private let pool: SMBConnectionPool

    init(
        profileID: String,
        rootPath: String = "",
        profileStore: SMBProfileStore,
        pool: SMBConnectionPool
    ) throws {
        self.profileID = profileID
        self.rootPath = try SMBPath.validated(rootPath, allowsEmpty: true)
        self.profileStore = profileStore
        self.pool = pool
    }

    func listFiles(relativeTo root: String) async throws -> [SMBResourceEntry] {
        let path = try await resolvedPath(root, allowsEmpty: true)
        return try await pool.withSession(
            profileID: profileID,
            retryReadOnlyOperation: true
        ) { session in
            try await session.list(path: path, recursive: true)
        }
    }

    func listDirectories(relativeTo root: String) async throws -> [String] {
        let path = try await resolvedPath(root, allowsEmpty: true)
        return try await pool.withSession(
            profileID: profileID,
            retryReadOnlyOperation: true
        ) { session in
            try await session.listDirectories(path: path)
        }
    }

    func fileDescriptor(at relativePath: String) async throws -> SMBResourceEntry? {
        let path = try await resolvedPath(relativePath, allowsEmpty: false)
        return try await pool.withSession(
            profileID: profileID,
            retryReadOnlyOperation: true
        ) { session in
            try await session.descriptor(path: path)
        }
    }

    func readFile(at relativePath: String, range: GalleryResourceReadRange?) async throws -> Data {
        let path = try await resolvedPath(relativePath, allowsEmpty: false)
        return try await pool.withSession(
            profileID: profileID,
            retryReadOnlyOperation: true
        ) { session in
            try await session.read(path: path, range: range)
        }
    }

    func itemExists(at relativePath: String) async throws -> Bool {
        let path = try await resolvedPath(relativePath, allowsEmpty: true)
        return try await pool.withSession(
            profileID: profileID,
            retryReadOnlyOperation: true
        ) { session in
            try await session.itemKind(path: path) != nil
        }
    }

    func ensureDirectory(at relativePath: String) async throws {
        let path = try await resolvedPath(relativePath, allowsEmpty: true)
        guard !path.isEmpty else { return }
        try await pool.withSession(profileID: profileID) { session in
            try await SMBSessionDirectoryOperations.ensureDirectory(path, session: session)
        }
    }

    func removeItem(at relativePath: String) async throws {
        let path = try await resolvedPath(relativePath, allowsEmpty: false)
        try await pool.withSession(profileID: profileID) { session in
            guard try await session.itemKind(path: path) != nil else { return }
            try await session.removeItem(path: path)
        }
    }

    func moveItem(from sourcePath: String, to destinationPath: String) async throws {
        let source = try await resolvedPath(sourcePath, allowsEmpty: false)
        let destination = try await resolvedPath(destinationPath, allowsEmpty: false)
        try await pool.withSession(profileID: profileID) { session in
            try await session.moveItem(from: source, to: destination)
        }
    }

    func writeFile(_ data: Data, at relativePath: String) async throws {
        let path = try await resolvedPath(relativePath, allowsEmpty: false)
        try await pool.withSession(profileID: profileID) { session in
            try await session.write(data, path: path)
        }
    }

    func uploadFile(at localURL: URL, to relativePath: String) async throws {
        let path = try await resolvedPath(relativePath, allowsEmpty: false)
        try await pool.withSession(profileID: profileID) { session in
            try await session.upload(localURL: localURL, path: path)
        }
    }

    private func resolvedPath(_ relativePath: String, allowsEmpty: Bool) async throws -> String {
        guard let profile = await profileStore.profile(id: profileID) else {
            throw AppError.file(.notFound)
        }
        let child = try SMBPath.validated(relativePath, allowsEmpty: allowsEmpty)
        return SMBPath.join(profile.basePath, rootPath, child)
    }
}

enum SMBSessionDirectoryOperations {
    static func ensureDirectory(
        _ path: String,
        session: any SMBClientSession
    ) async throws {
        let components = path.split(separator: "/").map(String.init)
        var current = ""
        for component in components {
            current = current.isEmpty ? component : "\(current)/\(component)"
            switch try await session.itemKind(path: current) {
            case .directory:
                continue
            case .file:
                throw AppError.file(.conflict)
            case nil:
                do {
                    try await session.createDirectory(path: current)
                } catch AppError.file(.conflict) {
                    guard try await session.itemKind(path: current) == .directory else {
                        throw AppError.file(.conflict)
                    }
                }
            }
        }
    }
}

enum SMBPath {
    static func validated(_ raw: String, allowsEmpty: Bool) throws -> String {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalized.isEmpty {
            if allowsEmpty { return "" }
            throw AppError.file(.invalidFormat)
        }
        do {
            return try GalleryResourcePath(normalized).value
        } catch {
            throw AppError.file(.invalidFormat)
        }
    }

    static func join(_ components: String...) -> String {
        components.filter { !$0.isEmpty }.joined(separator: "/")
    }
}

/// Read-through cache for remote originals. Descriptors validate cached bytes against remote size
/// and modification time; range reads use an already-valid local file but do not force a full
/// download solely to satisfy a small request.
public actor SMBCachedResourceTransport: SMBResourceTransport {
    private struct Record: Codable, Sendable {
        var relativePath: String
        var cacheName: String
        var byteCount: Int64
        var modifiedAt: Date?
        var lastAccessedAt: Date
        var verifiedAt: Date
    }

    private struct Index: Codable, Sendable {
        static let currentVersion = 1

        var version = currentVersion
        var records: [String: Record]
    }

    private let upstream: any SMBResourceTransport
    private let rootURL: URL
    private let indexURL: URL
    private let maximumByteCount: Int64
    private let validationInterval: TimeInterval
    private let fileManager: FileManager
    private var records: [String: Record]

    public init(
        upstream: any SMBResourceTransport,
        rootURL: URL,
        maximumByteCount: Int64 = 512 * 1_024 * 1_024,
        validationInterval: TimeInterval = 60,
        fileManager: FileManager = .default
    ) throws {
        self.upstream = upstream
        self.rootURL = rootURL.standardizedFileURL
        indexURL = self.rootURL.appendingPathComponent("index-v1.json")
        self.maximumByteCount = max(1_024 * 1_024, maximumByteCount)
        self.validationInterval = max(0, validationInterval)
        self.fileManager = fileManager
        do {
            try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
            if let data = try? Data(contentsOf: indexURL),
               let index = try? JSONDecoder().decode(Index.self, from: data),
               index.version == Index.currentVersion {
                records = index.records
            } else {
                records = [:]
            }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableRoot = self.rootURL
            try? mutableRoot.setResourceValues(values)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    public func listFiles(relativeTo root: String) async throws -> [SMBResourceEntry] {
        try await upstream.listFiles(relativeTo: root)
    }

    public func fileDescriptor(at relativePath: String) async throws -> SMBResourceEntry? {
        try await upstream.fileDescriptor(at: relativePath)
    }

    public func readFile(
        at relativePath: String,
        range: GalleryResourceReadRange?
    ) async throws -> Data {
        let safePath = try SMBPath.validated(relativePath, allowsEmpty: false)
        let now = Date()
        if let cached = try cachedDataIfValid(path: safePath, at: now, range: range) {
            return cached
        }
        if let range {
            return try await upstream.readFile(at: safePath, range: range)
        }

        guard let descriptor = try await upstream.fileDescriptor(at: safePath) else {
            removeRecord(path: safePath)
            throw AppError.file(.notFound)
        }
        let data = try await upstream.readFile(at: safePath, range: nil)
        guard Int64(data.count) == descriptor.byteCount else {
            throw AppError.file(.corrupt)
        }
        try store(data, descriptor: descriptor, path: safePath, now: now)
        return data
    }

    public func clear() throws {
        for record in records.values {
            try? fileManager.removeItem(at: rootURL.appendingPathComponent(record.cacheName))
        }
        records.removeAll()
        try persistIndex()
    }

    private func cachedDataIfValid(
        path: String,
        at now: Date,
        range: GalleryResourceReadRange?
    ) throws -> Data? {
        guard var record = records[path] else { return nil }
        let fileURL = rootURL.appendingPathComponent(record.cacheName)
        guard fileManager.fileExists(atPath: fileURL.path) else {
            records.removeValue(forKey: path)
            return nil
        }
        if now.timeIntervalSince(record.verifiedAt) >= validationInterval {
            return nil
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        } catch {
            removeRecord(path: path)
            return nil
        }
        guard Int64(data.count) == record.byteCount else {
            removeRecord(path: path)
            return nil
        }
        record.lastAccessedAt = now
        records[path] = record
        try? persistIndex()
        guard let range else { return data }
        guard range.offset < data.count else { return Data() }
        let start = Int(range.offset)
        return data.subdata(in: start..<min(data.count, start + range.length))
    }

    private func store(
        _ data: Data,
        descriptor: SMBResourceEntry,
        path: String,
        now: Date
    ) throws {
        let cacheName = Self.cacheName(for: path)
        let destination = rootURL.appendingPathComponent(cacheName)
        do {
            try data.write(to: destination, options: [.atomic])
            records[path] = Record(
                relativePath: path,
                cacheName: cacheName,
                byteCount: Int64(data.count),
                modifiedAt: descriptor.modifiedAt,
                lastAccessedAt: now,
                verifiedAt: now
            )
            try evictIfNeeded(excluding: path)
            try persistIndex()
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func evictIfNeeded(excluding protectedPath: String) throws {
        var total = records.values.reduce(Int64(0)) { $0 + max(0, $1.byteCount) }
        guard total > maximumByteCount else { return }
        for record in records.values
            .filter({ $0.relativePath != protectedPath })
            .sorted(by: { $0.lastAccessedAt < $1.lastAccessedAt }) {
            try? fileManager.removeItem(at: rootURL.appendingPathComponent(record.cacheName))
            records.removeValue(forKey: record.relativePath)
            total -= max(0, record.byteCount)
            if total <= maximumByteCount { break }
        }
    }

    private func removeRecord(path: String) {
        guard let record = records.removeValue(forKey: path) else { return }
        try? fileManager.removeItem(at: rootURL.appendingPathComponent(record.cacheName))
        try? persistIndex()
    }

    private func persistIndex() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        do {
            try encoder.encode(Index(records: records)).write(to: indexURL, options: [.atomic])
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private static func cacheName(for path: String) -> String {
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".cache"
    }
}
