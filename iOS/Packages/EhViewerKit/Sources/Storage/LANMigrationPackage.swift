import Domain
import Foundation

public typealias LANMigrationDatabaseExporter = @Sendable (URL) async throws -> Void
public typealias LANLegacyDataImporter = @Sendable (UInt16, Data) async throws -> Void

struct LANMigrationPackageState: Codable, Sendable {
    static let currentVersion = 2

    var version = currentVersion
    var manifest: LANMigrationWireManifest
    var sourcePaths: [String: String]
    var createdAt: Date
}

struct LANMigrationPackage: Sendable {
    var state: LANMigrationPackageState
    var stateURL: URL

    var manifest: LANMigrationWireManifest { state.manifest }

    func sourceURL(for path: String) throws -> URL {
        guard let rawPath = state.sourcePaths[path] else {
            throw AppError.file(.notFound)
        }
        return URL(fileURLWithPath: rawPath, isDirectory: false)
    }

    static func load(from stateURL: URL) throws -> Self {
        let state = try LANMigrationJSON.decoder.decode(
            LANMigrationPackageState.self,
            from: Data(contentsOf: stateURL)
        )
        guard state.version == LANMigrationPackageState.currentVersion,
              try LANMigrationManifestValidator.digest(for: state.manifest)
                == state.manifest.manifestSHA256 else {
            throw LANMigrationProtocolError.checksumMismatch
        }
        return Self(state: state, stateURL: stateURL)
    }
}

struct LANMigrationPackageBuilder: @unchecked Sendable {
    let rootURL: URL
    let downloadRoot: URL
    let settingsStore: UserDefaultsSettingsStore
    let databaseExporter: LANMigrationDatabaseExporter
    let fileManager: FileManager

    init(
        rootURL: URL,
        downloadRoot: URL,
        settingsStore: UserDefaultsSettingsStore,
        databaseExporter: @escaping LANMigrationDatabaseExporter,
        fileManager: FileManager = .default
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.downloadRoot = downloadRoot.standardizedFileURL
        self.settingsStore = settingsStore
        self.databaseExporter = databaseExporter
        self.fileManager = fileManager
    }

    func build(components: [LANMigrationComponent]) async throws -> LANMigrationPackage {
        let normalized = Array(Set(components)).sorted { $0.rawValue < $1.rawValue }
        guard !normalized.isEmpty else { throw AppError.file(.invalidFormat) }
        let sessionID = UUID()
        let sessionRoot = rootURL
            .appendingPathComponent("Outgoing", isDirectory: true)
            .appendingPathComponent(sessionID.uuidString.lowercased(), isDirectory: true)
        let snapshotRoot = sessionRoot.appendingPathComponent("Snapshot", isDirectory: true)
        try fileManager.createDirectory(at: snapshotRoot, withIntermediateDirectories: true)

        var sources: [String: URL] = [:]
        if normalized.contains(.database) {
            let destination = snapshotRoot
                .appendingPathComponent("database", isDirectory: true)
                .appendingPathComponent("eh.db", isDirectory: false)
            try await databaseExporter(destination)
            sources["database/eh.db"] = destination
        }
        if normalized.contains(.settings) {
            let destination = snapshotRoot
                .appendingPathComponent("settings", isDirectory: true)
                .appendingPathComponent("settings.plist", isDirectory: false)
            try await settingsStore.exportMigrationSnapshot(to: destination)
            sources["settings/settings.plist"] = destination
        }
        if normalized.contains(.downloads) {
            for (path, source) in try downloadableFiles() {
                sources["downloads/\(path)"] = source
            }
        }

        var entries: [LANMigrationManifestEntry] = []
        for path in sources.keys.sorted() {
            guard let source = sources[path] else { continue }
            let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            entries.append(LANMigrationManifestEntry(
                path: path,
                component: component(for: path),
                size: Int64(values.fileSize ?? 0),
                sha256: try LANChecksum.sha256(fileAt: source)
            ))
        }
        var manifest = LANMigrationWireManifest(
            sessionID: sessionID,
            protocolVersion: LANMigrationProtocol.currentVersion,
            components: normalized,
            entries: entries,
            manifestSHA256: ""
        )
        manifest.manifestSHA256 = try LANMigrationManifestValidator.digest(for: manifest)
        let stateURL = sessionRoot.appendingPathComponent("package-v2.json", isDirectory: false)
        let state = LANMigrationPackageState(
            manifest: manifest,
            sourcePaths: sources.mapValues(\.path),
            createdAt: Date()
        )
        try LANMigrationJSON.encoder.encode(state).write(to: stateURL, options: .atomic)
        return LANMigrationPackage(state: state, stateURL: stateURL)
    }

    private func downloadableFiles() throws -> [(String, URL)] {
        guard fileManager.fileExists(atPath: downloadRoot.path) else { return [] }
        let excludedTopLevel = Set([
            ".MaintenanceTrash", ".StorageMigration", ".NASIntegrity",
            ".NASDeletionQueue", ".LocalGalleryArchive"
        ])
        guard let enumerator = fileManager.enumerator(
            at: downloadRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }
        var results: [(String, URL)] = []
        while let url = enumerator.nextObject() as? URL {
            let relative = String(url.path.dropFirst(downloadRoot.path.count + 1))
            guard let first = relative.split(separator: "/").first.map(String.init) else { continue }
            if excludedTopLevel.contains(first) {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            let values = try url.resourceValues(
                forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            )
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isRegularFile == true {
                try LANMigrationManifestValidator.validate(relativePath: relative)
                results.append((relative, url))
            }
        }
        return results.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    private func component(for path: String) -> LANMigrationComponent {
        if path.hasPrefix("database/") { return .database }
        if path.hasPrefix("settings/") { return .settings }
        return .downloads
    }
}

enum LANMigrationManifestValidator {
    private struct DigestSeed: Codable {
        var sessionID: UUID
        var protocolVersion: Int
        var components: [LANMigrationComponent]
        var entries: [LANMigrationManifestEntry]
    }

    static func digest(for manifest: LANMigrationWireManifest) throws -> String {
        let seed = DigestSeed(
            sessionID: manifest.sessionID,
            protocolVersion: manifest.protocolVersion,
            components: manifest.components,
            entries: manifest.entries
        )
        return LANChecksum.sha256(try LANMigrationJSON.encoder.encode(seed))
    }

    static func validate(_ manifest: LANMigrationWireManifest) throws {
        guard manifest.protocolVersion == LANMigrationProtocol.currentVersion,
              manifest.entries.count <= 2_000_000,
              manifest.entries.allSatisfy({ $0.size >= 0 }),
              try digest(for: manifest) == manifest.manifestSHA256 else {
            throw LANMigrationProtocolError.checksumMismatch
        }
        var paths = Set<String>()
        for entry in manifest.entries {
            try validate(relativePath: entry.path)
            guard paths.insert(entry.path).inserted,
                  entry.path.hasPrefix(entry.component.rawValue + "/") else {
                throw LANMigrationProtocolError.invalidPath
            }
        }
    }

    static func validate(relativePath: String) throws {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"),
              relativePath.utf8.count <= 4_096 else {
            throw LANMigrationProtocolError.invalidPath
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw LANMigrationProtocolError.invalidPath
        }
    }
}

private struct LANMigrationReceiveCheckpoint: Codable, Sendable {
    static let currentVersion = 2

    var version = currentVersion
    var manifest: LANMigrationWireManifest
    var receivedOffsets: [String: Int64]
    var updatedAt: Date
}

struct LANMigrationInboxProgress: Sendable {
    var totalFiles: Int
    var completedFiles: Int
    var totalBytes: Int64
    var receivedBytes: Int64
    var currentFile: String?
}

final class LANMigrationInbox: @unchecked Sendable {
    private let rootURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private var checkpoint: LANMigrationReceiveCheckpoint?

    init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL.standardizedFileURL
        self.fileManager = fileManager
    }

    func accept(_ manifest: LANMigrationWireManifest) throws -> LANMigrationInboxProgress {
        try lock.withLock {
            try LANMigrationManifestValidator.validate(manifest)
            let sessionRoot = sessionRoot(for: manifest.sessionID)
            let checkpointURL = sessionRoot.appendingPathComponent("checkpoint-v2.json")
            if let data = try? Data(contentsOf: checkpointURL),
               let stored = try? LANMigrationJSON.decoder.decode(
                   LANMigrationReceiveCheckpoint.self,
                   from: data
               ),
               stored.version == LANMigrationReceiveCheckpoint.currentVersion,
               stored.manifest.manifestSHA256 == manifest.manifestSHA256 {
                checkpoint = stored
                try reconcileFiles()
            } else {
                if fileManager.fileExists(atPath: sessionRoot.path) {
                    try fileManager.removeItem(at: sessionRoot)
                }
                try fileManager.createDirectory(
                    at: payloadRoot(for: manifest.sessionID),
                    withIntermediateDirectories: true
                )
                checkpoint = LANMigrationReceiveCheckpoint(
                    manifest: manifest,
                    receivedOffsets: [:],
                    updatedAt: Date()
                )
                try persistCheckpoint()
            }
            return progress()
        }
    }

    func nextRequest() throws -> LANMigrationFileRequest? {
        try lock.withLock {
            guard let checkpoint else { throw LANMigrationProtocolError.malformedPayload }
            for entry in checkpoint.manifest.entries {
                let offset = min(checkpoint.receivedOffsets[entry.path] ?? 0, entry.size)
                if offset < entry.size {
                    return LANMigrationFileRequest(
                        sessionID: checkpoint.manifest.sessionID,
                        path: entry.path,
                        offset: offset
                    )
                }
                let target = try targetURL(for: entry.path, sessionID: checkpoint.manifest.sessionID)
                if !fileManager.fileExists(atPath: target.path)
                    || (try? LANChecksum.sha256(fileAt: target)) != entry.sha256 {
                    try? fileManager.removeItem(at: target)
                    self.checkpoint?.receivedOffsets[entry.path] = 0
                    try persistCheckpoint()
                    return LANMigrationFileRequest(
                        sessionID: checkpoint.manifest.sessionID,
                        path: entry.path,
                        offset: 0
                    )
                }
            }
            return nil
        }
    }

    func append(_ chunk: LANMigrationWireChunk) throws -> LANMigrationInboxProgress {
        try lock.withLock {
            guard var checkpoint,
                  checkpoint.manifest.sessionID == chunk.header.sessionID,
                  let entry = checkpoint.manifest.entries.first(where: {
                      $0.path == chunk.header.path
                  }) else {
                throw LANMigrationProtocolError.malformedPayload
            }
            let expectedOffset = checkpoint.receivedOffsets[entry.path] ?? 0
            guard chunk.header.offset == expectedOffset,
                  chunk.header.length == chunk.data.count,
                  chunk.header.offset >= 0,
                  chunk.header.offset + Int64(chunk.data.count) <= entry.size else {
                throw LANMigrationProtocolError.malformedPayload
            }
            let target = try targetURL(for: entry.path, sessionID: checkpoint.manifest.sessionID)
            try fileManager.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if !fileManager.fileExists(atPath: target.path) {
                guard expectedOffset == 0 else { throw LANMigrationProtocolError.truncatedPayload }
                _ = fileManager.createFile(atPath: target.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            let physicalSize = try handle.seekToEnd()
            guard physicalSize == UInt64(expectedOffset) else {
                throw LANMigrationProtocolError.truncatedPayload
            }
            try handle.write(contentsOf: chunk.data)
            try handle.synchronize()
            let nextOffset = expectedOffset + Int64(chunk.data.count)
            checkpoint.receivedOffsets[entry.path] = nextOffset
            checkpoint.updatedAt = Date()
            self.checkpoint = checkpoint

            if nextOffset == entry.size {
                guard try LANChecksum.sha256(fileAt: target) == entry.sha256 else {
                    try? fileManager.removeItem(at: target)
                    self.checkpoint?.receivedOffsets[entry.path] = 0
                    try persistCheckpoint()
                    throw LANMigrationProtocolError.checksumMismatch
                }
            }
            try persistCheckpoint()
            return progress(currentFile: entry.path)
        }
    }

    func finish() throws -> LANMigrationPendingImport {
        try lock.withLock {
            guard let checkpoint else { throw LANMigrationProtocolError.malformedPayload }
            guard try nextRequestUnlocked() == nil else {
                throw LANMigrationProtocolError.truncatedPayload
            }
            var pending = LANMigrationPendingImport(
                manifest: checkpoint.manifest,
                sessionDirectoryName: checkpoint.manifest.sessionID.uuidString.lowercased(),
                installedComponents: [],
                createdAt: Date()
            )
            let pendingURL = rootURL.appendingPathComponent("pending-v2.json")
            try LANMigrationJSON.encoder.encode(pending).write(to: pendingURL, options: .atomic)
            // Keep a mutable value here to make the intentional persisted state explicit.
            pending.installedComponents = []
            return pending
        }
    }

    func discardActiveSession() throws {
        try lock.withLock {
            guard let sessionID = checkpoint?.manifest.sessionID else { return }
            let sessionRoot = sessionRoot(for: sessionID)
            if fileManager.fileExists(atPath: sessionRoot.path) {
                try fileManager.removeItem(at: sessionRoot)
            }
            checkpoint = nil
        }
    }

    private func reconcileFiles() throws {
        guard var checkpoint else { return }
        for entry in checkpoint.manifest.entries {
            let target = try targetURL(for: entry.path, sessionID: checkpoint.manifest.sessionID)
            let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            if size < 0 || size > entry.size {
                try? fileManager.removeItem(at: target)
                checkpoint.receivedOffsets[entry.path] = 0
            } else {
                checkpoint.receivedOffsets[entry.path] = size
            }
        }
        checkpoint.updatedAt = Date()
        self.checkpoint = checkpoint
        try persistCheckpoint()
    }

    private func nextRequestUnlocked() throws -> LANMigrationFileRequest? {
        guard let checkpoint else { return nil }
        for entry in checkpoint.manifest.entries {
            guard checkpoint.receivedOffsets[entry.path] == entry.size else {
                return LANMigrationFileRequest(
                    sessionID: checkpoint.manifest.sessionID,
                    path: entry.path,
                    offset: checkpoint.receivedOffsets[entry.path] ?? 0
                )
            }
            let target = try targetURL(for: entry.path, sessionID: checkpoint.manifest.sessionID)
            guard try LANChecksum.sha256(fileAt: target) == entry.sha256 else {
                return LANMigrationFileRequest(
                    sessionID: checkpoint.manifest.sessionID,
                    path: entry.path,
                    offset: 0
                )
            }
        }
        return nil
    }

    private func progress(currentFile: String? = nil) -> LANMigrationInboxProgress {
        guard let checkpoint else {
            return LANMigrationInboxProgress(
                totalFiles: 0,
                completedFiles: 0,
                totalBytes: 0,
                receivedBytes: 0,
                currentFile: currentFile
            )
        }
        return LANMigrationInboxProgress(
            totalFiles: checkpoint.manifest.entries.count,
            completedFiles: checkpoint.manifest.entries.lazy.filter {
                checkpoint.receivedOffsets[$0.path] == $0.size
            }.count,
            totalBytes: checkpoint.manifest.totalBytes,
            receivedBytes: checkpoint.manifest.entries.reduce(0) {
                $0 + min($1.size, max(0, checkpoint.receivedOffsets[$1.path] ?? 0))
            },
            currentFile: currentFile
        )
    }

    private func persistCheckpoint() throws {
        guard let checkpoint else { return }
        let directory = sessionRoot(for: checkpoint.manifest.sessionID)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try LANMigrationJSON.encoder.encode(checkpoint).write(
            to: directory.appendingPathComponent("checkpoint-v2.json"),
            options: .atomic
        )
    }

    private func targetURL(for path: String, sessionID: UUID) throws -> URL {
        try LANMigrationManifestValidator.validate(relativePath: path)
        let root = payloadRoot(for: sessionID)
        let target = root.appendingPathComponent(path, isDirectory: false).standardizedFileURL
        guard target.path.hasPrefix(root.path + "/") else {
            throw LANMigrationProtocolError.invalidPath
        }
        return target
    }

    private func sessionRoot(for sessionID: UUID) -> URL {
        rootURL
            .appendingPathComponent("Incoming", isDirectory: true)
            .appendingPathComponent(sessionID.uuidString.lowercased(), isDirectory: true)
    }

    private func payloadRoot(for sessionID: UUID) -> URL {
        sessionRoot(for: sessionID).appendingPathComponent("Payload", isDirectory: true)
    }
}

struct LANMigrationPendingImport: Codable, Sendable {
    var manifest: LANMigrationWireManifest
    var sessionDirectoryName: String
    var installedComponents: [LANMigrationComponent]
    var createdAt: Date
}

public enum LANMigrationBootstrap {
    /// Installs a fully verified inbox before DatabaseWriter or download workers are constructed.
    /// The journal is rewritten after each component, so a force-quit continues at the next launch.
    @discardableResult
    public static func applyPendingImport(
        rootURL: URL,
        databaseURL: URL,
        downloadRoot: URL,
        defaults: UserDefaults = .standard,
        validateDatabase: (URL) throws -> Void = { _ in },
        fileManager: FileManager = .default
    ) throws -> Bool {
        let rootURL = rootURL.standardizedFileURL
        let pendingURL = rootURL.appendingPathComponent("pending-v2.json")
        guard fileManager.fileExists(atPath: pendingURL.path) else { return false }
        var pending = try LANMigrationJSON.decoder.decode(
            LANMigrationPendingImport.self,
            from: Data(contentsOf: pendingURL)
        )
        try LANMigrationManifestValidator.validate(pending.manifest)
        guard pending.sessionDirectoryName
            == pending.manifest.sessionID.uuidString.lowercased() else {
            throw LANMigrationProtocolError.invalidPath
        }
        let payloadRoot = rootURL
            .appendingPathComponent("Incoming", isDirectory: true)
            .appendingPathComponent(pending.sessionDirectoryName, isDirectory: true)
            .appendingPathComponent("Payload", isDirectory: true)
        if pending.manifest.components.contains(.downloads),
           !pending.installedComponents.contains(.downloads),
           !fileManager.fileExists(
               atPath: payloadRoot.appendingPathComponent("downloads", isDirectory: true).path
           ),
           try installedDownloadsMatch(
               pending.manifest,
               downloadRoot: downloadRoot,
               fileManager: fileManager
           ) {
            // The directory move is atomic, but termination can occur before the next journal
            // write. Recognize that completed move instead of treating the missing inbox as loss.
            pending.installedComponents.append(.downloads)
            try persist(pending, at: pendingURL)
        }
        try verifyPayload(
            pending.manifest,
            excluding: Set(pending.installedComponents),
            at: payloadRoot,
            fileManager: fileManager
        )
        let backupRoot = rootURL
            .appendingPathComponent("Backups", isDirectory: true)
            .appendingPathComponent(pending.sessionDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: backupRoot, withIntermediateDirectories: true)

        if pending.manifest.components.contains(.database),
           !pending.installedComponents.contains(.database) {
            let source = payloadRoot.appendingPathComponent("database/eh.db")
            guard fileManager.fileExists(atPath: source.path) else {
                throw LANMigrationProtocolError.truncatedPayload
            }
            try validateDatabase(source)
            try backupDatabaseFiles(databaseURL, to: backupRoot, fileManager: fileManager)
            try? fileManager.removeItem(at: URL(fileURLWithPath: databaseURL.path + "-wal"))
            try? fileManager.removeItem(at: URL(fileURLWithPath: databaseURL.path + "-shm"))
            try replaceFile(at: databaseURL, with: source, fileManager: fileManager)
            pending.installedComponents.append(.database)
            try persist(pending, at: pendingURL)
        }

        if pending.manifest.components.contains(.downloads),
           !pending.installedComponents.contains(.downloads) {
            let source = payloadRoot.appendingPathComponent("downloads", isDirectory: true)
            try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
            let backup = backupRoot.appendingPathComponent("Downloads", isDirectory: true)
            if fileManager.fileExists(atPath: downloadRoot.path),
               !fileManager.fileExists(atPath: backup.path) {
                try fileManager.moveItem(at: downloadRoot, to: backup)
            } else if fileManager.fileExists(atPath: downloadRoot.path) {
                try fileManager.removeItem(at: downloadRoot)
            }
            try fileManager.createDirectory(
                at: downloadRoot.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: source, to: downloadRoot)
            pending.installedComponents.append(.downloads)
            try persist(pending, at: pendingURL)
        }

        if pending.manifest.components.contains(.settings),
           !pending.installedComponents.contains(.settings) {
            let source = payloadRoot.appendingPathComponent("settings/settings.plist")
            guard fileManager.fileExists(atPath: source.path) else {
                throw LANMigrationProtocolError.truncatedPayload
            }
            let backup = backupRoot.appendingPathComponent("settings.plist")
            if !fileManager.fileExists(atPath: backup.path) {
                try UserDefaultsMigration.writeSnapshot(from: defaults, to: backup)
            }
            try UserDefaultsMigration.applySnapshot(at: source, to: defaults)
            pending.installedComponents.append(.settings)
            try persist(pending, at: pendingURL)
        }

        try? fileManager.removeItem(at: pendingURL)
        let sessionRoot = payloadRoot.deletingLastPathComponent()
        try? fileManager.removeItem(at: sessionRoot)
        return true
    }

    private static func verifyPayload(
        _ manifest: LANMigrationWireManifest,
        excluding installedComponents: Set<LANMigrationComponent>,
        at payloadRoot: URL,
        fileManager: FileManager
    ) throws {
        for entry in manifest.entries where !installedComponents.contains(entry.component) {
            try LANMigrationManifestValidator.validate(relativePath: entry.path)
            let url = payloadRoot.appendingPathComponent(entry.path).standardizedFileURL
            guard url.path.hasPrefix(payloadRoot.path + "/"),
                  fileManager.fileExists(atPath: url.path),
                  (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                    == entry.size,
                  try LANChecksum.sha256(fileAt: url) == entry.sha256 else {
                throw LANMigrationProtocolError.checksumMismatch
            }
        }
    }

    private static func backupDatabaseFiles(
        _ databaseURL: URL,
        to backupRoot: URL,
        fileManager: FileManager
    ) throws {
        for source in [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm")
        ] where fileManager.fileExists(atPath: source.path) {
            let backup = backupRoot.appendingPathComponent(source.lastPathComponent)
            guard !fileManager.fileExists(atPath: backup.path) else { continue }
            try fileManager.copyItem(at: source, to: backup)
        }
    }

    private static func installedDownloadsMatch(
        _ manifest: LANMigrationWireManifest,
        downloadRoot: URL,
        fileManager: FileManager
    ) throws -> Bool {
        let entries = manifest.entries.filter { $0.component == .downloads }
        for entry in entries {
            let prefix = "downloads/"
            guard entry.path.hasPrefix(prefix) else { return false }
            let relative = String(entry.path.dropFirst(prefix.count))
            let url = downloadRoot.appendingPathComponent(relative).standardizedFileURL
            guard url.path.hasPrefix(downloadRoot.path + "/"),
                  fileManager.fileExists(atPath: url.path),
                  (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                    == entry.size,
                  try LANChecksum.sha256(fileAt: url) == entry.sha256 else { return false }
        }
        return true
    }

    private static func replaceFile(
        at destination: URL,
        with source: URL,
        fileManager: FileManager
    ) throws {
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let temporary = destination
            .deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).lan-import")
        try? fileManager.removeItem(at: temporary)
        try fileManager.copyItem(at: source, to: temporary)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }

    private static func persist(_ pending: LANMigrationPendingImport, at url: URL) throws {
        try LANMigrationJSON.encoder.encode(pending).write(to: url, options: .atomic)
    }
}
