import Domain
import Foundation

public actor SMBStorageService: SMBStorageManaging, SMBDownloadStorageBackend {
    private struct GalleryKey: Hashable, Sendable {
        var profileID: String
        var directoryName: String
    }

    private struct CommitJournal: Codable, Sendable {
        enum Phase: String, Codable, Sendable {
            case uploading
            case destinationBackedUp
            case promoted
        }

        static let currentVersion = 1

        var version = currentVersion
        var identifier: String
        var galleryID: Int64
        var directoryName: String
        var profileID: String
        var localOriginalsPath: String
        var stagingPath: String
        var backupPath: String
        var uploadedByteCounts: [String: Int64]
        var phase: Phase
    }

    private let profileStore: SMBProfileStore
    private let pool: SMBConnectionPool
    private let galleryStorage: UnifiedGalleryStorage
    private let cacheRoot: URL
    private let journalRoot: URL
    private let fileManager: FileManager
    private let readCacheByteLimit: Int64
    private var cachedTransports: [GalleryKey: SMBCachedResourceTransport] = [:]

    public init(
        settings: any SettingsStore,
        secureStorage: any SecureStore,
        galleryStorage: UnifiedGalleryStorage = UnifiedGalleryStorage()
    ) {
        let profileStore = SMBProfileStore(settings: settings, secureStorage: secureStorage)
        self.profileStore = profileStore
        pool = SMBConnectionPool(profileStore: profileStore)
        self.galleryStorage = galleryStorage
        fileManager = .default
        readCacheByteLimit = 512 * 1_024 * 1_024
        cacheRoot = Self.defaultCacheRoot()
        journalRoot = Self.defaultJournalRoot()
    }

    init(
        settings: any SettingsStore,
        secureStorage: any SecureStore,
        galleryStorage: UnifiedGalleryStorage = UnifiedGalleryStorage(),
        sessionFactory: any SMBClientSessionFactory,
        cacheRoot: URL,
        journalRoot: URL,
        readCacheByteLimit: Int64 = 512 * 1_024 * 1_024,
        fileManager: FileManager = .default
    ) {
        let profileStore = SMBProfileStore(settings: settings, secureStorage: secureStorage)
        self.profileStore = profileStore
        pool = SMBConnectionPool(profileStore: profileStore, factory: sessionFactory)
        self.galleryStorage = galleryStorage
        self.cacheRoot = cacheRoot.standardizedFileURL
        self.journalRoot = journalRoot.standardizedFileURL
        self.readCacheByteLimit = readCacheByteLimit
        self.fileManager = fileManager
    }

    public func smbProfiles() async -> [SMBStorageProfile] {
        await profileStore.profiles()
    }

    public func selectedDownloadStorage() async -> DownloadOriginalsStorageSelection {
        await profileStore.selection()
    }

    public func selectedSMBProfileID() async -> String? {
        guard case let .smb(profileID) = await profileStore.selection() else { return nil }
        return profileID
    }

    public func saveAndTestSMBProfile(
        _ candidate: SMBStorageProfile,
        password: String?
    ) async throws -> SMBStorageProfile {
        let profile = try SMBProfileStore.validated(candidate)
        let testPassword: String
        if let password {
            testPassword = password
        } else {
            testPassword = try await profileStore.password(profileID: profile.id)
        }
        try await connectionTest(profile: profile, password: testPassword)
        let saved = try await profileStore.save(profile, password: password)
        await pool.invalidate(profileID: saved.id)
        cachedTransports = cachedTransports.filter { $0.key.profileID != saved.id }
        return saved
    }

    public func testSMBProfile(id: String) async throws {
        guard let profile = await profileStore.profile(id: id) else {
            throw AppError.file(.notFound)
        }
        let password = try await profileStore.password(profileID: id)
        try await connectionTest(profile: profile, password: password)
        await pool.invalidate(profileID: id)
    }

    public func selectLocalDownloadStorage() async {
        await profileStore.selectLocal()
    }

    public func selectSMBDownloadStorage(profileID: String) async throws {
        try await profileStore.select(profileID: profileID)
    }

    public func removeSMBProfile(id: String) async throws {
        await pool.invalidate(profileID: id)
        cachedTransports = cachedTransports.filter { $0.key.profileID != id }
        try await profileStore.remove(id: id)
    }

    public func commitDownload(_ request: SMBDownloadCommitRequest) async throws {
        try await commitDownload(request, progress: nil)
    }

    func commitDownload(
        _ request: SMBDownloadCommitRequest,
        progress: (@Sendable (_ fileName: String, _ completedFiles: Int, _ completedBytes: Int64) async -> Void)?
    ) async throws {
        try Task.checkCancellation()
        guard request.galleryID >= 0,
              await profileStore.profile(id: request.profileID) != nil else {
            throw AppError.file(.notFound)
        }
        let directoryName = try Self.validatedDirectoryName(request.directoryName)
        let originalsURL = request.localOriginalsDirectory.standardizedFileURL
        guard originalsURL.isFileURL,
              (try? originalsURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw AppError.file(.notFound)
        }
        try ensureLocalDirectories()

        let journalURL = journalURL(galleryID: request.galleryID, profileID: request.profileID)
        var journal = try loadJournal(at: journalURL) ?? CommitJournal(
            identifier: UUID().uuidString,
            galleryID: request.galleryID,
            directoryName: directoryName,
            profileID: request.profileID,
            localOriginalsPath: originalsURL.path,
            stagingPath: ".ehviewer-staging/\(request.galleryID)-\(UUID().uuidString)",
            backupPath: ".ehviewer-backup/\(request.galleryID)-\(UUID().uuidString)",
            uploadedByteCounts: [:],
            phase: .uploading
        )
        guard journal.version == CommitJournal.currentVersion,
              journal.galleryID == request.galleryID,
              journal.profileID == request.profileID,
              journal.directoryName == directoryName else {
            throw AppError.file(.corrupt)
        }
        journal.localOriginalsPath = originalsURL.path
        try saveJournal(journal, at: journalURL)

        let transport = try NativeSMBTransport(
            profileID: request.profileID,
            profileStore: profileStore,
            pool: pool
        )
        try await recoverPromotionIfNeeded(
            journal: &journal,
            transport: transport,
            journalURL: journalURL
        )
        if journal.phase == .promoted {
            try await finishPromotedJournal(journal, transport: transport, journalURL: journalURL)
            return
        }

        let files = try localOriginalFiles(in: originalsURL)
        guard !files.isEmpty else { throw AppError.file(.notFound) }
        let stagingOriginals = journal.stagingPath
        try await transport.ensureDirectory(at: stagingOriginals)
        try await transport.ensureDirectory(at: ".ehviewer-backup")

        var completedBytes: Int64 = 0
        for (offset, fileURL) in files.enumerated() {
            try Task.checkCancellation()
            let name = fileURL.lastPathComponent
            let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
                throw AppError.file(.corrupt)
            }
            let byteCount = Int64(size)
            let destination = SMBPath.join(stagingOriginals, name)
            if journal.uploadedByteCounts[name] == byteCount,
               try await transport.fileDescriptor(at: destination)?.byteCount == byteCount {
                completedBytes += byteCount
                await progress?(name, offset + 1, completedBytes)
                continue
            }
            try await transport.uploadFile(at: fileURL, to: destination)
            guard try await transport.fileDescriptor(at: destination)?.byteCount == byteCount else {
                throw AppError.file(.corrupt)
            }
            journal.uploadedByteCounts[name] = byteCount
            try saveJournal(journal, at: journalURL)
            completedBytes += byteCount
            await progress?(name, offset + 1, completedBytes)
        }

        if try await transport.itemExists(at: directoryName) {
            if try await transport.itemExists(at: journal.backupPath) {
                try await transport.removeItem(at: journal.backupPath)
            }
            try await transport.moveItem(from: directoryName, to: journal.backupPath)
        }
        journal.phase = .destinationBackedUp
        try saveJournal(journal, at: journalURL)
        try Task.checkCancellation()
        try await transport.moveItem(from: journal.stagingPath, to: directoryName)
        journal.phase = .promoted
        try saveJournal(journal, at: journalURL)
        try await finishPromotedJournal(journal, transport: transport, journalURL: journalURL)
        cachedTransports.removeValue(
            forKey: GalleryKey(profileID: request.profileID, directoryName: directoryName)
        )
    }

    func migrationOriginals(
        profileID: String,
        directoryName: String
    ) async throws -> [SMBResourceEntry] {
        guard await profileStore.profile(id: profileID) != nil else {
            throw AppError.file(.notFound)
        }
        let safeDirectory = try Self.validatedDirectoryName(directoryName)
        let transport = try NativeSMBTransport(
            profileID: profileID,
            rootPath: safeDirectory,
            profileStore: profileStore,
            pool: pool
        )
        var entries = try await transport.listFiles(relativeTo: "")
        if !Self.containsFlatImages(entries) {
            entries = try await transport.listFiles(relativeTo: "originals")
        }
        return entries.compactMap { entry in
            let normalized = entry.relativePath.replacingOccurrences(of: "\\", with: "/")
            guard !normalized.contains("/"),
                  (try? GalleryResourcePath(normalized)) != nil,
                  Self.supportedImageExtensions.contains(
                    URL(fileURLWithPath: normalized).pathExtension.lowercased()
                  ) else { return nil }
            return SMBResourceEntry(
                relativePath: normalized,
                byteCount: entry.byteCount,
                modifiedAt: entry.modifiedAt
            )
        }.sorted {
            $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
    }

    func readMigrationOriginal(
        profileID: String,
        directoryName: String,
        fileName: String,
        range: GalleryResourceReadRange
    ) async throws -> Data {
        let safeDirectory = try Self.validatedDirectoryName(directoryName)
        let safeName = try SMBPath.validated(fileName, allowsEmpty: false)
        guard !safeName.contains("/") else { throw AppError.file(.invalidFormat) }
        let transport = try NativeSMBTransport(
            profileID: profileID,
            rootPath: safeDirectory,
            profileStore: profileStore,
            pool: pool
        )
        do {
            return try await transport.readFile(at: safeName, range: range)
        } catch let error as AppError where error == .file(.notFound) {
            return try await transport.readFile(
                at: SMBPath.join("originals", safeName),
                range: range
            )
        }
    }

    func removeMigratedRemoteGallery(
        galleryID: Int64,
        directoryName: String,
        profileID: String
    ) async throws {
        try await deleteDownload(
            galleryID: galleryID,
            directoryName: directoryName,
            profileID: profileID
        )
    }

    func integrityRootDirectories(profileID: String) async throws -> [String] {
        guard await profileStore.profile(id: profileID) != nil else {
            throw AppError.file(.notFound)
        }
        let transport = try NativeSMBTransport(
            profileID: profileID,
            profileStore: profileStore,
            pool: pool
        )
        return try await transport.listDirectories(relativeTo: "")
    }

    func integrityOriginalCount(
        profileID: String,
        directoryName: String
    ) async throws -> Int {
        do {
            let entries = try await migrationOriginals(
                profileID: profileID,
                directoryName: directoryName
            )
            return entries.count
        } catch let error as AppError where error == .file(.notFound) {
            // The gallery directory exists but has no readable source images yet.
            return 0
        }
    }

    /// Moves a damaged or extra gallery into a recoverable NAS-side DEL directory. Repeating the
    /// operation after the source has already moved is a no-op.
    func moveIntegrityGalleryToTrash(
        profileID: String,
        directoryName: String,
        galleryID: Int64
    ) async throws {
        guard galleryID >= 0 else { throw AppError.file(.invalidFormat) }
        let safeDirectory = try Self.validatedDirectoryName(directoryName)
        let transport = try NativeSMBTransport(
            profileID: profileID,
            profileStore: profileStore,
            pool: pool
        )
        guard try await transport.itemExists(at: safeDirectory) else { return }
        try await transport.ensureDirectory(at: "DEL")
        let timestamp = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
        let suffix = UUID().uuidString.prefix(8)
        let destination = SMBPath.join(
            "DEL",
            "\(galleryID)-\(timestamp)-\(suffix)-\(safeDirectory)"
        )
        try await transport.moveItem(from: safeDirectory, to: destination)
        cachedTransports.removeValue(
            forKey: GalleryKey(profileID: profileID, directoryName: safeDirectory)
        )
    }

    /// Executes one durable deletion request. A missing source is success because a previous
    /// attempt may have completed the atomic move before the process was interrupted.
    func performQueuedDeletion(_ task: NASDeletionTask) async throws {
        guard task.galleryID >= 0 else { throw AppError.file(.invalidFormat) }
        let safeDirectory = try Self.validatedDirectoryName(task.directoryName)
        guard safeDirectory.caseInsensitiveCompare("DEL") != .orderedSame else {
            throw AppError.file(.invalidFormat)
        }
        let transport = try NativeSMBTransport(
            profileID: task.profileID,
            profileStore: profileStore,
            pool: pool
        )
        if try await transport.itemExists(at: safeDirectory) {
            try await transport.ensureDirectory(at: "DEL")
            var targetName = safeDirectory
            var destination = SMBPath.join("DEL", targetName)
            if try await transport.itemExists(at: destination) {
                let timestamp = Int64((task.createdAt.timeIntervalSince1970 * 1_000).rounded())
                let base = "\(task.galleryID)__deleted_\(timestamp)"
                targetName = base
                destination = SMBPath.join("DEL", targetName)
                var collision = 1
                while try await transport.itemExists(at: destination) {
                    targetName = "\(base)_\(collision)"
                    destination = SMBPath.join("DEL", targetName)
                    collision += 1
                }
            }
            try await transport.moveItem(from: safeDirectory, to: destination)
        }

        // A cancelled SMB commit can leave recoverable staging/backup paths. Once deletion is
        // durable, those artifacts belong to the same request and must converge as well.
        let url = journalURL(galleryID: task.galleryID, profileID: task.profileID)
        if let journal = try loadJournal(at: url) {
            if try await transport.itemExists(at: journal.stagingPath) {
                try await transport.removeItem(at: journal.stagingPath)
            }
            if try await transport.itemExists(at: journal.backupPath) {
                try await transport.removeItem(at: journal.backupPath)
            }
        }
        try? fileManager.removeItem(at: url)
        cachedTransports.removeValue(
            forKey: GalleryKey(profileID: task.profileID, directoryName: safeDirectory)
        )
    }

    /// Cancels an unpromoted local-to-SMB commit without touching a previously valid gallery.
    /// Promotion itself is atomic and is treated as completed once its journal reaches `.promoted`.
    func discardUnpromotedCommit(galleryID: Int64, profileID: String) async {
        let url = journalURL(galleryID: galleryID, profileID: profileID)
        guard var journal = try? loadJournal(at: url) else { return }
        guard let transport = try? NativeSMBTransport(
            profileID: profileID,
            profileStore: profileStore,
            pool: pool
        ) else { return }
        do {
            if journal.phase == .destinationBackedUp,
               !(try await transport.itemExists(at: journal.directoryName)),
               try await transport.itemExists(at: journal.backupPath) {
                try await transport.moveItem(from: journal.backupPath, to: journal.directoryName)
                journal.phase = .uploading
                try saveJournal(journal, at: url)
            }
            guard journal.phase != .promoted else { return }
            if try await transport.itemExists(at: journal.stagingPath) {
                try await transport.removeItem(at: journal.stagingPath)
            }
            if try await transport.itemExists(at: journal.backupPath) {
                try await transport.removeItem(at: journal.backupPath)
            }
            try? fileManager.removeItem(at: url)
        } catch {
            // The persistent journal remains authoritative if cleanup cannot finish offline.
        }
    }

    public func page(
        galleryID: Int64,
        directoryName: String,
        profileID: String,
        index: Int
    ) async throws -> ReaderPageContent? {
        guard galleryID >= 0, index >= 0,
              await profileStore.profile(id: profileID) != nil else {
            throw AppError.file(.notFound)
        }
        let safeDirectory = try Self.validatedDirectoryName(directoryName)
        let transport = try await cachedTransport(
            profileID: profileID,
            directoryName: safeDirectory
        )
        var sourceRoot = ""
        var entries = try await transport.listFiles(relativeTo: sourceRoot)
        if !Self.containsFlatImages(entries) {
            sourceRoot = "originals"
            entries = try await transport.listFiles(relativeTo: sourceRoot)
        }
        let oneBased = index + 1
        guard let entry = entries.first(where: { entry in
            let name = URL(fileURLWithPath: entry.relativePath).lastPathComponent
            return Int(URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent) == oneBased
                && Self.supportedImageExtensions.contains(
                    URL(fileURLWithPath: name).pathExtension.lowercased()
                )
        }) else { return nil }
        let relativePath = SMBPath.join(sourceRoot, entry.relativePath)
        let data = try await transport.readFile(at: relativePath, range: nil)
        guard !data.isEmpty else { throw AppError.file(.corrupt) }
        let fileExtension = URL(fileURLWithPath: entry.relativePath).pathExtension.lowercased()
        return ReaderPageContent(
            data: data,
            contentType: Self.contentType(for: fileExtension),
            fileExtension: fileExtension,
            origin: .smb
        )
    }

    public func deleteDownload(
        galleryID: Int64,
        directoryName: String,
        profileID: String
    ) async throws {
        try await performQueuedDeletion(NASDeletionTask(
            galleryID: galleryID,
            profileID: profileID,
            directoryName: directoryName
        ))
    }

    public func resumePendingCommits() async -> Bool {
        do {
            try ensureLocalDirectories()
            let urls = try fileManager.contentsOfDirectory(
                at: journalRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension == "json" }
            var succeeded = true
            for url in urls {
                try Task.checkCancellation()
                guard let journal = try loadJournal(at: url) else { continue }
                do {
                    try await commitDownload(SMBDownloadCommitRequest(
                        galleryID: journal.galleryID,
                        directoryName: journal.directoryName,
                        profileID: journal.profileID,
                        localOriginalsDirectory: URL(fileURLWithPath: journal.localOriginalsPath)
                    ))
                } catch {
                    succeeded = false
                }
            }
            return succeeded
        } catch {
            return false
        }
    }

    private func connectionTest(profile: SMBStorageProfile, password: String) async throws {
        try await pool.withTemporarySession(profile: profile, password: password) { session in
            let probeDirectory = SMBPath.join(
                profile.basePath,
                ".ehviewer-test-\(UUID().uuidString)"
            )
            try await SMBSessionDirectoryOperations.ensureDirectory(
                probeDirectory,
                session: session
            )
            let probePath = SMBPath.join(probeDirectory, "probe")
            do {
                try await session.write(Data([0x45]), path: probePath)
                guard try await session.read(path: probePath, range: nil) == Data([0x45]) else {
                    throw AppError.file(.corrupt)
                }
                try await session.removeItem(path: probeDirectory)
            } catch {
                try? await session.removeItem(path: probeDirectory)
                throw error
            }
        }
    }

    private func cachedTransport(
        profileID: String,
        directoryName: String
    ) async throws -> SMBCachedResourceTransport {
        let key = GalleryKey(profileID: profileID, directoryName: directoryName)
        if let existing = cachedTransports[key] { return existing }
        try ensureLocalDirectories()
        let upstream = try NativeSMBTransport(
            profileID: profileID,
            rootPath: directoryName,
            profileStore: profileStore,
            pool: pool
        )
        let cache = try SMBCachedResourceTransport(
            upstream: upstream,
            rootURL: cacheRoot
                .appendingPathComponent(Self.cacheComponent(profileID), isDirectory: true)
                .appendingPathComponent(Self.cacheComponent(directoryName), isDirectory: true),
            maximumByteCount: readCacheByteLimit
        )
        cachedTransports[key] = cache
        let reader = SMBGalleryStorageReader(
            profileID: "\(profileID):\(directoryName)",
            transport: cache,
            roots: try SMBResourceRoots(originals: "")
        )
        await galleryStorage.register(reader)
        return cache
    }

    private static func containsFlatImages(_ entries: [SMBResourceEntry]) -> Bool {
        entries.contains { entry in
            let normalized = entry.relativePath.replacingOccurrences(of: "\\", with: "/")
            return !normalized.contains("/")
                && supportedImageExtensions.contains(
                    URL(fileURLWithPath: normalized).pathExtension.lowercased()
                )
        }
    }

    private func recoverPromotionIfNeeded(
        journal: inout CommitJournal,
        transport: NativeSMBTransport,
        journalURL: URL
    ) async throws {
        guard journal.phase == .destinationBackedUp else { return }
        let stagingExists = try await transport.itemExists(at: journal.stagingPath)
        let destinationExists = try await transport.itemExists(at: journal.directoryName)
        if stagingExists {
            if destinationExists { try await transport.removeItem(at: journal.directoryName) }
            try await transport.moveItem(from: journal.stagingPath, to: journal.directoryName)
            journal.phase = .promoted
            try saveJournal(journal, at: journalURL)
        } else if destinationExists {
            journal.phase = .promoted
            try saveJournal(journal, at: journalURL)
        } else if try await transport.itemExists(at: journal.backupPath) {
            try await transport.moveItem(from: journal.backupPath, to: journal.directoryName)
            journal.phase = .uploading
            journal.uploadedByteCounts.removeAll()
            try saveJournal(journal, at: journalURL)
        } else {
            throw AppError.file(.corrupt)
        }
    }

    private func finishPromotedJournal(
        _ journal: CommitJournal,
        transport: NativeSMBTransport,
        journalURL: URL
    ) async throws {
        if try await transport.itemExists(at: journal.backupPath) {
            try await transport.removeItem(at: journal.backupPath)
        }
        try? fileManager.removeItem(at: journalURL)
    }

    private func localOriginalFiles(in directory: URL) throws -> [URL] {
        do {
            return try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ).filter {
                Self.supportedImageExtensions.contains($0.pathExtension.lowercased())
            }.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        } catch {
            throw AppError.file(.notReadable)
        }
    }

    private func ensureLocalDirectories() throws {
        do {
            try fileManager.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: journalRoot, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableCache = cacheRoot
            var mutableJournal = journalRoot
            try? mutableCache.setResourceValues(values)
            try? mutableJournal.setResourceValues(values)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func journalURL(galleryID: Int64, profileID: String) -> URL {
        journalRoot.appendingPathComponent(
            "\(galleryID)-\(Self.cacheComponent(profileID)).json",
            isDirectory: false
        )
    }

    private func loadJournal(at url: URL) throws -> CommitJournal? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let decoder = JSONDecoder()
            let journal = try decoder.decode(CommitJournal.self, from: Data(contentsOf: url))
            guard journal.version == CommitJournal.currentVersion else {
                throw AppError.file(.corrupt)
            }
            return journal
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.corrupt)
        }
    }

    private func saveJournal(_ journal: CommitJournal, at url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            try encoder.encode(journal).write(to: url, options: [.atomic])
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private static func validatedDirectoryName(_ value: String) throws -> String {
        let normalized = try SMBPath.validated(value, allowsEmpty: false)
        guard !normalized.contains("/") else { throw AppError.file(.invalidFormat) }
        return normalized
    }

    private static func cacheComponent(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func contentType(for fileExtension: String) -> String? {
        switch fileExtension {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic", "heif": "image/heif"
        case "avif": "image/avif"
        default: nil
        }
    }

    private static let supportedImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"
    ]

    private static func defaultCacheRoot() -> URL {
        let base = (try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("EhViewer/SMB", isDirectory: true)
    }

    private static func defaultJournalRoot() -> URL {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("EhViewer/SMBCommits", isDirectory: true)
    }
}
