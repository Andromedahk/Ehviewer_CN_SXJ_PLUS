import Domain
import Foundation

enum GalleryDownloadMetadataState: Equatable, Sendable {
    case missing
    case valid
    case corrupt
}

struct GalleryDownloadDiskEntry: Equatable, Sendable {
    let directoryName: String
    let gidFromDirectoryName: Int64?
    let spiderInfo: SpiderInfo?
    let metadataState: GalleryDownloadMetadataState
    let pageIndices: Set<Int>
    let imageFileCount: Int
    let byteCount: Int64

    var gid: Int64? { spiderInfo?.gid ?? gidFromDirectoryName }
}

actor GalleryDownloadFileStore {
    static let supportedExtensions = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"
    ]

    nonisolated let rootURL: URL
    nonisolated let stagingRoot: URL

    private let queueURL: URL
    private let maintenanceJournalURL: URL
    private let maintenanceTrashRoot: URL
    private let fileManager: FileManager
    private var directoryNamesByGID: [Int64: String] = [:]

    init(rootURL: URL, fileManager: FileManager = .default) throws {
        self.rootURL = rootURL.standardizedFileURL
        stagingRoot = self.rootURL.appendingPathComponent("Staging", isDirectory: true)
        queueURL = self.rootURL.appendingPathComponent("queue-v1.json", isDirectory: false)
        maintenanceJournalURL = self.rootURL
            .appendingPathComponent("maintenance-v1.json", isDirectory: false)
        maintenanceTrashRoot = self.rootURL
            .appendingPathComponent(".MaintenanceTrash", isDirectory: true)
        self.fileManager = fileManager
        do {
            try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableRoot = self.rootURL
            try? mutableRoot.setResourceValues(values)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    func load() throws -> [GalleryDownloadCheckpoint] {
        guard fileManager.fileExists(atPath: queueURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: queueURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let queue = try decoder.decode(PersistedDownloadQueue.self, from: data)
            guard queue.version == PersistedDownloadQueue.currentVersion else {
                throw AppError.file(.invalidFormat)
            }
            return queue.downloads
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.corrupt)
        }
    }

    func save(_ downloads: [GalleryDownloadCheckpoint]) throws {
        do {
            let queue = PersistedDownloadQueue(downloads: downloads)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .millisecondsSince1970
            let data = try encoder.encode(queue)
            try data.write(to: queueURL, options: [.atomic])
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    /// Finishes a previously confirmed cleanup after a process interruption. Every journal item
    /// is confined to a direct child of the download root, so replay cannot escape the library.
    func recoverMaintenanceTransaction() throws {
        guard fileManager.fileExists(atPath: maintenanceJournalURL.path) else { return }
        let journal: MaintenanceJournal
        do {
            journal = try JSONDecoder().decode(
                MaintenanceJournal.self,
                from: Data(contentsOf: maintenanceJournalURL)
            )
        } catch {
            quarantineMaintenanceJournal()
            return
        }
        guard journal.version == MaintenanceJournal.currentVersion else {
            quarantineMaintenanceJournal()
            return
        }
        try fileManager.createDirectory(at: maintenanceTrashRoot, withIntermediateDirectories: true)
        for item in journal.items {
            let source = try directChild(named: item.directoryName)
            let trash = maintenanceTrashRoot.appendingPathComponent(item.trashName, isDirectory: true)
            if fileManager.fileExists(atPath: source.path) {
                if fileManager.fileExists(atPath: trash.path) {
                    try fileManager.removeItem(at: trash)
                }
                try fileManager.moveItem(at: source, to: trash)
            }
            if fileManager.fileExists(atPath: trash.path) {
                try fileManager.removeItem(at: trash)
            }
        }
        try? fileManager.removeItem(at: maintenanceJournalURL)
        removeTrashRootIfEmpty()
    }

    func inventory() throws -> [GalleryDownloadDiskEntry] {
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw AppError.file(.notReadable)
        }
        return urls.compactMap { url in
            guard url.lastPathComponent != stagingRoot.lastPathComponent,
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return nil
            }
            return diskEntry(at: url)
        }.sorted { $0.directoryName.localizedStandardCompare($1.directoryName) == .orderedAscending }
    }

    /// Ensures a gallery uses the Android-compatible `<gid>-<title>` directory and a flat image
    /// layout. Older `gid/originals` downloads are migrated in place before any new write.
    func prepareGallery(
        _ gallery: Gallery,
        preferredDirectoryName: String? = nil,
        migratesLegacyName: Bool = true
    ) throws -> String {
        guard gallery.gid >= 0 else { throw AppError.file(.invalidFormat) }
        let generatedName = GalleryDownloadDirectoryNaming.directoryName(for: gallery)
        let preferred = preferredDirectoryName.flatMap {
            Self.isGalleryDirectoryName($0, gid: gallery.gid)
                && (!migratesLegacyName || $0 != String(gallery.gid))
                ? $0 : nil
        }
        let canonicalName = preferred ?? generatedName
        let canonical = try directChild(named: canonicalName)
        if !fileManager.fileExists(atPath: canonical.path),
           let legacy = existingGalleryDirectory(gid: gallery.gid, excluding: canonicalName) {
            do {
                try fileManager.moveItem(at: legacy, to: canonical)
            } catch {
                throw AppError.file(.notWritable)
            }
        }
        try normalizeDirectoryContents(at: canonical)
        directoryNamesByGID[gallery.gid] = canonicalName
        return canonicalName
    }

    func normalizeDirectory(_ entry: GalleryDownloadDiskEntry, gallery: Gallery) throws -> String {
        guard gallery.gid >= 0 else { throw AppError.file(.invalidFormat) }
        let generatedName = GalleryDownloadDirectoryNaming.directoryName(for: gallery)
        let canonicalName = entry.directoryName == String(gallery.gid)
            ? generatedName : entry.directoryName
        var directory = try directChild(named: entry.directoryName)
        let canonical = try directChild(named: canonicalName)
        if entry.directoryName != canonicalName {
            guard !fileManager.fileExists(atPath: canonical.path) else {
                throw AppError.file(.notWritable)
            }
            do {
                try fileManager.moveItem(at: directory, to: canonical)
                directory = canonical
            } catch {
                throw AppError.file(.notWritable)
            }
        }

        try normalizeDirectoryContents(at: directory)
        directoryNamesByGID[gallery.gid] = canonicalName
        return canonicalName
    }

    private func normalizeDirectoryContents(at directory: URL) throws {
        let legacyOriginals = directory.appendingPathComponent("originals", isDirectory: true)
        let metadata = directory.appendingPathComponent("metadata", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: metadata, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: legacyOriginals.path) {
                let legacyFiles = try fileManager.contentsOfDirectory(
                    at: legacyOriginals,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
                for source in legacyFiles where Self.supportedExtensions.contains(
                    source.pathExtension.lowercased()
                ) {
                    let destination = directory.appendingPathComponent(source.lastPathComponent)
                    if !fileManager.fileExists(atPath: destination.path) {
                        try fileManager.moveItem(at: source, to: destination)
                    } else if try Data(contentsOf: source, options: [.mappedIfSafe])
                        == Data(contentsOf: destination, options: [.mappedIfSafe]) {
                        try fileManager.removeItem(at: source)
                    } else {
                        throw AppError.file(.conflict)
                    }
                }
                if (try fileManager.contentsOfDirectory(atPath: legacyOriginals.path)).isEmpty {
                    try fileManager.removeItem(at: legacyOriginals)
                }
            }
            let children = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            for child in children {
                guard (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                else { continue }
                let fileExtension = child.pathExtension.lowercased()
                if Self.supportedExtensions.contains(fileExtension),
                   let oneBased = Int(child.deletingPathExtension().lastPathComponent),
                   oneBased > 0 {
                    let destination = directory.appendingPathComponent(
                        Self.pageFileName(index: oneBased - 1, fileExtension: fileExtension)
                    )
                    if child != destination, !fileManager.fileExists(atPath: destination.path) {
                        try fileManager.moveItem(at: child, to: destination)
                    }
                } else if child.lastPathComponent == ".ehviewer"
                    || child.lastPathComponent == "gallery.ehviewer" {
                    let destination = metadata.appendingPathComponent("gallery.ehviewer")
                    if !fileManager.fileExists(atPath: destination.path) {
                        try fileManager.moveItem(at: child, to: destination)
                    }
                }
            }
            let hiddenLegacyMetadata = directory.appendingPathComponent(".ehviewer")
            let canonicalMetadata = metadata.appendingPathComponent("gallery.ehviewer")
            if fileManager.fileExists(atPath: hiddenLegacyMetadata.path),
               !fileManager.fileExists(atPath: canonicalMetadata.path) {
                try fileManager.moveItem(at: hiddenLegacyMetadata, to: canonicalMetadata)
            }
        } catch {
            if let error = error as? AppError { throw error }
            throw AppError.file(.notWritable)
        }
    }

    /// Permanently clears directories only after an atomic journal records every target. If the
    /// app is terminated between move and removal, `recoverMaintenanceTransaction` completes it.
    func deleteRedundantDirectories(named directoryNames: [String]) throws {
        let uniqueNames = Array(Set(directoryNames)).sorted()
        guard !uniqueNames.isEmpty else { return }
        try recoverMaintenanceTransaction()
        let items = try uniqueNames.map { name -> MaintenanceJournal.Item in
            _ = try directChild(named: name)
            guard name != stagingRoot.lastPathComponent,
                  name != maintenanceTrashRoot.lastPathComponent else {
                throw AppError.file(.notWritable)
            }
            return MaintenanceJournal.Item(
                directoryName: name,
                trashName: "\(UUID().uuidString)-\(name)"
            )
        }
        let journal = MaintenanceJournal(items: items)
        do {
            try fileManager.createDirectory(at: maintenanceTrashRoot, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(journal).write(to: maintenanceJournalURL, options: [.atomic])
            try recoverMaintenanceTransaction()
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    func removePageFiles(gid: Int64) throws {
        guard gid >= 0 else { throw AppError.file(.invalidFormat) }
        let originals = originalsDirectory(gid)
        guard fileManager.fileExists(atPath: originals.path) else { return }
        do {
            let roots = [
                originals,
                originals.appendingPathComponent("originals", isDirectory: true)
            ]
            for root in roots where fileManager.fileExists(atPath: root.path) {
                for url in try fileManager.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) where Self.supportedExtensions.contains(url.pathExtension.lowercased()) {
                    try fileManager.removeItem(at: url)
                }
            }
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    func originalsDirectoryURL(gid: Int64) throws -> URL {
        guard gid >= 0 else { throw AppError.file(.invalidFormat) }
        return originalsDirectory(gid)
    }

    func completedPageIndices(for gallery: Gallery) -> Set<Int> {
        guard gallery.gid >= 0 else { return [] }
        let originals = originalsDirectory(gallery.gid)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: originals,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return Set(urls.compactMap { url in
            guard Self.supportedExtensions.contains(url.pathExtension.lowercased()) else {
                return nil
            }
            let stem = url.deletingPathExtension().lastPathComponent
            guard let oneBased = Int(stem), oneBased > 0 else { return nil }
            return oneBased - 1
        })
    }

    func loadPage(gallery: Gallery, index: Int) throws -> ReaderPageContent? {
        guard gallery.gid >= 0, index >= 0 else { throw AppError.file(.invalidFormat) }
        let originals = originalsDirectory(gallery.gid)
        for fileExtension in Self.supportedExtensions {
            let url = originals.appendingPathComponent(
                Self.pageFileName(index: index, fileExtension: fileExtension),
                isDirectory: false
            )
            guard fileManager.fileExists(atPath: url.path) else { continue }
            guard Self.isLikelyImage(at: url) else { throw AppError.file(.corrupt) }
            do {
                return ReaderPageContent(
                    data: try Data(contentsOf: url, options: [.mappedIfSafe]),
                    contentType: Self.contentType(fileExtension: fileExtension),
                    fileExtension: fileExtension,
                    origin: .downloadDirectory
                )
            } catch let error as AppError {
                throw error
            } catch {
                throw AppError.file(.notReadable)
            }
        }
        return nil
    }

    func adopt(
        payload: ReaderPagePayload,
        gallery: Gallery,
        index: Int
    ) throws -> (content: ReaderPageContent, byteCount: Int64, fileExtension: String) {
        guard gallery.gid >= 0, index >= 0, !payload.data.isEmpty else {
            throw AppError.file(.invalidFormat)
        }
        let candidateExtension = payload.fileExtension?.lowercased() ?? "jpg"
        let requestedExtension = Self.supportedExtensions.contains(candidateExtension)
            ? candidateExtension
            : "jpg"
        let sourceURL = URL(string: "https://reader.invalid/page.\(requestedExtension)")!
        let stagedURL = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: false)
        do {
            try payload.data.write(to: stagedURL, options: [.atomic])
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch {
            throw AppError.file(.notWritable)
        }
        let finalized = try finalize(
            stagedURL: stagedURL,
            job: BackgroundTransferJob(
                galleryID: gallery.gid,
                directoryName: resolvedDirectoryName(gallery.gid),
                pageIndex: index,
                attempt: 0,
                sourceURL: sourceURL,
                permitsRedirect: true
            ),
            response: BackgroundTransferResponse(
                statusCode: 200,
                finalURL: sourceURL,
                mimeType: payload.contentType,
                expectedByteCount: Int64(payload.data.count)
            )
        )
        return (
            content: ReaderPageContent(
                data: payload.data,
                contentType: payload.contentType
                    ?? Self.contentType(fileExtension: finalized.fileExtension),
                fileExtension: finalized.fileExtension,
                origin: .downloadDirectory
            ),
            byteCount: finalized.byteCount,
            fileExtension: finalized.fileExtension
        )
    }

    func loadSpiderInfo(for gallery: Gallery) -> SpiderInfo? {
        let url = metadataDirectory(gallery.gid).appendingPathComponent("gallery.ehviewer")
        guard let serialized = try? String(contentsOf: url, encoding: .utf8),
              let info = try? SpiderInfo(serialized: serialized),
              info.gid == gallery.gid,
              info.token == gallery.token else { return nil }
        return info
    }

    func finalize(
        stagedURL: URL,
        job: BackgroundTransferJob,
        response: BackgroundTransferResponse
    ) throws -> (byteCount: Int64, expectedByteCount: Int64?, fileExtension: String) {
        defer { try? fileManager.removeItem(at: stagedURL) }
        guard let statusCode = response.statusCode,
              (200..<300).contains(statusCode) else {
            throw AppError.network(.badResponse)
        }
        if !job.permitsRedirect,
           let finalURL = response.finalURL,
           finalURL.absoluteString != job.sourceURL.absoluteString {
            throw ReaderPageNetworkError.redirectedUnexpectedly
        }
        let values: URLResourceValues
        do {
            values = try stagedURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        } catch {
            throw AppError.file(.notReadable)
        }
        guard values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize > 0,
              Self.isLikelyImage(at: stagedURL) else {
            throw ReaderPageNetworkError.invalidImageData
        }

        let fileExtension = Self.fileExtension(
            mimeType: response.mimeType,
            fallbackURL: response.finalURL ?? job.sourceURL
        )
        let originals: URL
        if let directoryName = job.directoryName,
           Self.isGalleryDirectoryName(directoryName, gid: job.galleryID) {
            directoryNamesByGID[job.galleryID] = directoryName
            originals = try directChild(named: directoryName)
        } else {
            originals = originalsDirectory(job.galleryID)
        }
        do {
            try fileManager.createDirectory(at: originals, withIntermediateDirectories: true)
            let destination = originals.appendingPathComponent(
                Self.pageFileName(index: job.pageIndex, fileExtension: fileExtension),
                isDirectory: false
            )
            for oldExtension in Self.supportedExtensions where oldExtension != fileExtension {
                let old = originals.appendingPathComponent(
                    Self.pageFileName(index: job.pageIndex, fileExtension: oldExtension)
                )
                if fileManager.fileExists(atPath: old.path) { try? fileManager.removeItem(at: old) }
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: stagedURL, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch {
            throw AppError.file(.notWritable)
        }
        return (
            byteCount: Int64(fileSize),
            expectedByteCount: response.expectedByteCount,
            fileExtension: fileExtension
        )
    }

    func saveSpiderInfo(for checkpoint: GalleryDownloadCheckpoint) throws {
        var info = SpiderInfo(gid: checkpoint.gallery.gid, token: checkpoint.gallery.token)
        info.pages = checkpoint.pages.count
        info.previewPages = checkpoint.previewPageCount
        info.previewPerPage = checkpoint.previewPerPage
        info.pageTokens = checkpoint.pageTokens
        info.startPage = min(
            max(0, checkpoint.readerStartPage ?? 0),
            max(0, checkpoint.pages.count - 1)
        )
        let metadata = metadataDirectory(checkpoint.gallery.gid)
        do {
            try fileManager.createDirectory(at: metadata, withIntermediateDirectories: true)
            let serialized = try info.serialized()
            try Data(serialized.utf8).write(
                to: metadata.appendingPathComponent("gallery.ehviewer"),
                options: [.atomic]
            )
        } catch is DomainModelError {
            throw AppError.file(.invalidFormat)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    func saveStorageBindingManifest(
        directoryName: String,
        storageType: String,
        profileID: String?
    ) throws {
        let candidate = rootURL
            .appendingPathComponent(directoryName, isDirectory: true)
            .standardizedFileURL
        guard candidate.deletingLastPathComponent().path == rootURL.path,
              candidate.lastPathComponent == directoryName,
              !directoryName.isEmpty else {
            throw AppError.file(.invalidFormat)
        }
        let manifest = GalleryStorageBindingManifest(
            storageType: storageType,
            profileID: profileID
        )
        let metadata = candidate.appendingPathComponent("metadata", isDirectory: true)
        do {
            try fileManager.createDirectory(at: metadata, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(manifest).write(
                to: metadata.appendingPathComponent(".storage.json"),
                options: [.atomic]
            )
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    func saveLocalTagSnapshot(_ snapshot: LocalGalleryTagSnapshot) throws {
        guard snapshot.gid >= 0, snapshot.version == LocalGalleryTagSnapshot.currentVersion else {
            throw AppError.file(.invalidFormat)
        }
        let metadata = metadataDirectory(snapshot.gid)
        do {
            try fileManager.createDirectory(at: metadata, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(
                to: metadata.appendingPathComponent("\(snapshot.gid).extag"),
                options: [.atomic]
            )
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    func loadLocalTagSnapshot(gid: Int64) throws -> LocalGalleryTagSnapshot? {
        guard gid >= 0 else { throw AppError.file(.invalidFormat) }
        let url = metadataDirectory(gid).appendingPathComponent("\(gid).extag")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            let snapshot = try JSONDecoder().decode(
                LocalGalleryTagSnapshot.self,
                from: Data(contentsOf: url)
            )
            guard snapshot.version == LocalGalleryTagSnapshot.currentVersion,
                  snapshot.gid == gid else { throw AppError.file(.invalidFormat) }
            return snapshot
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.corrupt)
        }
    }

    func discardStagedFile(_ url: URL) {
        let candidate = url.standardizedFileURL
        guard candidate.deletingLastPathComponent().path == stagingRoot.path else { return }
        try? fileManager.removeItem(at: candidate)
    }

    func deleteGallery(gid: Int64) throws {
        guard gid >= 0 else { throw AppError.file(.invalidFormat) }
        let candidate = try directChild(named: resolvedDirectoryName(gid))
        let rootPath = rootURL.standardizedFileURL.path
        guard candidate.path == rootPath || candidate.path.hasPrefix(rootPath + "/") else {
            throw AppError.file(.notWritable)
        }
        guard fileManager.fileExists(atPath: candidate.path) else { return }
        do {
            try fileManager.removeItem(at: candidate)
            directoryNamesByGID.removeValue(forKey: gid)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    func galleryDirectoryName(_ gid: Int64) -> String { resolvedDirectoryName(gid) }

    private func diskEntry(at directory: URL) -> GalleryDownloadDiskEntry {
        let name = directory.lastPathComponent
        let gidFromName = Self.gid(fromDirectoryName: name)
        let metadataCandidates = [
            directory.appendingPathComponent("metadata/gallery.ehviewer"),
            directory.appendingPathComponent("gallery.ehviewer"),
            directory.appendingPathComponent(".ehviewer")
        ]
        let metadataURL = metadataCandidates.first {
            fileManager.fileExists(atPath: $0.path)
        }
        let spiderInfo: SpiderInfo?
        let metadataState: GalleryDownloadMetadataState
        if let metadataURL {
            if let serialized = try? String(contentsOf: metadataURL, encoding: .utf8),
               let parsed = try? SpiderInfo(serialized: serialized) {
                spiderInfo = parsed
                metadataState = .valid
            } else {
                spiderInfo = nil
                metadataState = .corrupt
            }
        } else {
            spiderInfo = nil
            metadataState = .missing
        }

        let legacyOriginals = directory.appendingPathComponent("originals", isDirectory: true)
        let flatImages = imageFiles(in: directory)
        let imageRoot = !flatImages.isEmpty || !fileManager.fileExists(atPath: legacyOriginals.path)
            ? directory : legacyOriginals
        let images = (try? fileManager.contentsOfDirectory(
            at: imageRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ))?.filter { url in
            Self.supportedExtensions.contains(url.pathExtension.lowercased())
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        } ?? []
        let indices = Set(images.compactMap { url -> Int? in
            guard let oneBased = Int(url.deletingPathExtension().lastPathComponent), oneBased > 0
            else { return nil }
            return oneBased - 1
        })
        return GalleryDownloadDiskEntry(
            directoryName: name,
            gidFromDirectoryName: gidFromName,
            spiderInfo: spiderInfo,
            metadataState: metadataState,
            pageIndices: indices,
            imageFileCount: images.count,
            byteCount: recursiveByteCount(at: directory)
        )
    }

    private func directChild(named name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw AppError.file(.invalidFormat)
        }
        let candidate = rootURL.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        guard candidate.deletingLastPathComponent().path == rootURL.path else {
            throw AppError.file(.notWritable)
        }
        return candidate
    }

    private func recursiveByteCount(at directory: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(max(0, values.fileSize ?? 0))
        }
        return total
    }

    private func removeTrashRootIfEmpty() {
        guard let children = try? fileManager.contentsOfDirectory(atPath: maintenanceTrashRoot.path),
              children.isEmpty else { return }
        try? fileManager.removeItem(at: maintenanceTrashRoot)
    }

    private func quarantineMaintenanceJournal() {
        let destination = rootURL.appendingPathComponent(
            ".maintenance-corrupt-\(UUID().uuidString).json",
            isDirectory: false
        )
        try? fileManager.moveItem(at: maintenanceJournalURL, to: destination)
    }

    private static func gid(fromDirectoryName name: String) -> Int64? {
        let prefix = name.split(separator: "-", maxSplits: 1).first.map(String.init) ?? name
        guard let gid = Int64(prefix), gid >= 0 else { return nil }
        return gid
    }

    private static func isGalleryDirectoryName(_ name: String, gid: Int64) -> Bool {
        guard let parsed = self.gid(fromDirectoryName: name), parsed == gid else { return false }
        return !name.isEmpty && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\")
    }

    private struct MaintenanceJournal: Codable {
        static let currentVersion = 1

        struct Item: Codable {
            let directoryName: String
            let trashName: String
        }

        var version = currentVersion
        let items: [Item]
    }

    private func originalsDirectory(_ gid: Int64) -> URL {
        rootURL.appendingPathComponent(resolvedDirectoryName(gid), isDirectory: true)
    }

    private func metadataDirectory(_ gid: Int64) -> URL {
        rootURL
            .appendingPathComponent(resolvedDirectoryName(gid), isDirectory: true)
            .appendingPathComponent("metadata", isDirectory: true)
    }

    private func resolvedDirectoryName(_ gid: Int64) -> String {
        if let bound = directoryNamesByGID[gid] { return bound }
        if let existing = existingGalleryDirectory(gid: gid) {
            return existing.lastPathComponent
        }
        return String(gid)
    }

    private func existingGalleryDirectory(gid: Int64, excluding name: String? = nil) -> URL? {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return urls.filter { url in
            url.lastPathComponent != name
                && Self.gid(fromDirectoryName: url.lastPathComponent) == gid
                && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }.max {
            $0.lastPathComponent.count < $1.lastPathComponent.count
        }
    }

    private func imageFiles(in directory: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ))?.filter {
            Self.supportedExtensions.contains($0.pathExtension.lowercased())
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        } ?? []
    }

    private static func pageFileName(index: Int, fileExtension: String) -> String {
        String(format: "%08d.%@", index + 1, fileExtension)
    }

    private static func isLikelyImage(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16), !data.isEmpty else { return false }
        let bytes = [UInt8](data)
        if bytes.count >= 3, bytes[0...2] == [0xFF, 0xD8, 0xFF] { return true }
        if bytes.count >= 8,
           Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            return true
        }
        if bytes.count >= 6,
           String(bytes: bytes[0..<6], encoding: .ascii)?.hasPrefix("GIF8") == true {
            return true
        }
        if bytes.count >= 12,
           String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP" {
            return true
        }
        return bytes.count >= 12 && String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp"
    }

    private static func fileExtension(mimeType: String?, fallbackURL: URL) -> String {
        switch mimeType?.lowercased() {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/heic", "image/heif": return "heic"
        case "image/avif": return "avif"
        default:
            let value = fallbackURL.pathExtension.lowercased()
            return supportedExtensions.contains(value) ? value : "jpg"
        }
    }

    private static func contentType(fileExtension: String) -> String? {
        switch fileExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic", "heif": "image/heic"
        case "avif": "image/avif"
        default: nil
        }
    }
}
