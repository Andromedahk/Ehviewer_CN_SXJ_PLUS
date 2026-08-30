import Domain
import Foundation

public struct ReaderStorageDirectories: Sendable {
    public let pageCache: URL
    public let progress: URL

    public init(pageCache: URL, progress: URL) {
        self.pageCache = pageCache
        self.progress = progress
    }

    public static func applicationDefault(
        fileManager: FileManager = .default
    ) throws -> ReaderStorageDirectories {
        let caches = try fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("EhViewer/ReaderPages", isDirectory: true)
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("EhViewer/ReaderMetadata", isDirectory: true)
        try fileManager.createDirectory(at: caches, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: applicationSupport, withIntermediateDirectories: true)
        var cacheValues = URLResourceValues()
        cacheValues.isExcludedFromBackup = true
        var mutableCaches = caches
        try? mutableCaches.setResourceValues(cacheValues)
        return ReaderStorageDirectories(pageCache: caches, progress: applicationSupport)
    }
}

public actor DiskReaderPageStore: ReaderPageStore {
    private static let supportedExtensions = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"
    ]

    private let rootURL: URL

    public init(rootURL: URL) throws {
        self.rootURL = rootURL.standardizedFileURL
        try FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
    }

    public func loadPage(gallery: Gallery, index: Int) throws -> ReaderPageContent? {
        guard index >= 0 else { throw AppError.file(.invalidFormat) }
        let directory = try galleryDirectory(gallery)
        for fileExtension in Self.supportedExtensions {
            let fileURL = directory.appendingPathComponent(filename(index, fileExtension))
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            do {
                return ReaderPageContent(
                    data: try Data(contentsOf: fileURL, options: [.mappedIfSafe]),
                    contentType: Self.contentType(for: fileExtension),
                    fileExtension: fileExtension,
                    origin: .cache
                )
            } catch {
                throw AppError.file(.notReadable)
            }
        }
        return nil
    }

    public func storePage(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload
    ) throws -> ReaderPageContent {
        guard index >= 0 else { throw AppError.file(.invalidFormat) }
        let directory = try galleryDirectory(gallery)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileExtension = Self.normalizedExtension(payload)
        let fileURL = directory.appendingPathComponent(filename(index, fileExtension))
        do {
            try payload.data.write(to: fileURL, options: [.atomic])
            for oldExtension in Self.supportedExtensions where oldExtension != fileExtension {
                let oldURL = directory.appendingPathComponent(filename(index, oldExtension))
                if FileManager.default.fileExists(atPath: oldURL.path) {
                    try? FileManager.default.removeItem(at: oldURL)
                }
            }
        } catch {
            throw AppError.file(.notWritable)
        }
        return ReaderPageContent(
            data: payload.data,
            contentType: payload.contentType ?? Self.contentType(for: fileExtension),
            fileExtension: fileExtension,
            origin: .cache
        )
    }

    public func removePage(gallery: Gallery, index: Int) throws {
        guard index >= 0 else { throw AppError.file(.invalidFormat) }
        let directory = try galleryDirectory(gallery)
        for fileExtension in Self.supportedExtensions {
            let fileURL = directory.appendingPathComponent(filename(index, fileExtension))
            if FileManager.default.fileExists(atPath: fileURL.path) {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                } catch {
                    throw AppError.file(.notWritable)
                }
            }
        }
    }

    private func galleryDirectory(_ gallery: Gallery) throws -> URL {
        guard gallery.gid >= 0 else { throw AppError.file(.invalidFormat) }
        return rootURL.appendingPathComponent(String(gallery.gid), isDirectory: true)
    }

    private func filename(_ index: Int, _ fileExtension: String) -> String {
        String(format: "%08d.%@", index + 1, fileExtension)
    }

    private static func normalizedExtension(_ payload: ReaderPagePayload) -> String {
        let proposed = payload.fileExtension?
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        if let proposed, supportedExtensions.contains(proposed) { return proposed }
        switch payload.contentType?.lowercased() {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/heic", "image/heif": return "heic"
        case "image/avif": return "avif"
        default: return "jpg"
        }
    }

    private static func contentType(for fileExtension: String) -> String {
        switch fileExtension {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic", "heif": "image/heic"
        case "avif": "image/avif"
        default: "application/octet-stream"
        }
    }
}

public actor DiskReaderProgressStore: ReaderProgressStore {
    private let rootURL: URL

    public init(rootURL: URL) throws {
        self.rootURL = rootURL.standardizedFileURL
        try FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
    }

    public func loadProgress(gallery: Gallery) throws -> SpiderInfo? {
        let fileURL = try progressURL(gallery)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: fileURL)
            guard let value = String(data: data, encoding: .utf8) else { return nil }
            let progress = try SpiderInfo(serialized: value)
            guard progress.gid == gallery.gid, progress.token == gallery.token else { return nil }
            return progress
        } catch is DomainModelError {
            return nil
        } catch {
            throw AppError.file(.notReadable)
        }
    }

    public func saveProgress(_ progress: SpiderInfo, gallery: Gallery) throws {
        let fileURL = try progressURL(gallery)
        do {
            let value = try progress.serialized()
            try Data(value.utf8).write(to: fileURL, options: [.atomic])
        } catch is DomainModelError {
            throw AppError.file(.invalidFormat)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private func progressURL(_ gallery: Gallery) throws -> URL {
        guard gallery.gid >= 0 else { throw AppError.file(.invalidFormat) }
        return rootURL.appendingPathComponent("\(gallery.gid).ehviewer", isDirectory: false)
    }
}

public struct LayeredReaderPageSource: Sendable {
    public let reader: any GalleryStorageReader
    public let origin: ReaderPageOrigin

    public init(reader: any GalleryStorageReader, origin: ReaderPageOrigin) {
        self.reader = reader
        self.origin = origin
    }
}

/// Adds downloaded directories, archives or SMB readers behind the writable read cache.
public struct LayeredReaderPageStore: ReaderPageStore {
    private let cache: any ReaderPageStore
    private let sources: [LayeredReaderPageSource]

    public init(cache: any ReaderPageStore, sources: [LayeredReaderPageSource]) {
        self.cache = cache
        self.sources = sources
    }

    public func loadPage(gallery: Gallery, index: Int) async throws -> ReaderPageContent? {
        if let cached = try await cache.loadPage(gallery: gallery, index: index) {
            return cached
        }
        for source in sources {
            let entries = try await source.reader.list(in: .original)
            guard entries.indices.contains(index) else { continue }
            let descriptor = entries[index]
            let data = try await source.reader.read(descriptor.locator, range: nil)
            let content = ReaderPageContent(
                data: data,
                contentType: descriptor.contentType,
                fileExtension: URL(fileURLWithPath: descriptor.locator.path.filename).pathExtension,
                origin: source.origin
            )
            if source.origin == .smb {
                _ = try? await cache.storePage(
                    gallery: gallery,
                    index: index,
                    payload: ReaderPagePayload(
                        data: content.data,
                        contentType: content.contentType,
                        fileExtension: content.fileExtension
                    )
                )
            }
            return content
        }
        return nil
    }

    public func storePage(
        gallery: Gallery,
        index: Int,
        payload: ReaderPagePayload
    ) async throws -> ReaderPageContent {
        try await cache.storePage(gallery: gallery, index: index, payload: payload)
    }

    public func removePage(gallery: Gallery, index: Int) async throws {
        // A forced network retry must never delete a formal download, archive member or SMB file.
        try await cache.removePage(gallery: gallery, index: index)
    }
}

/// Restores `.ehviewer` metadata from download/archive/SMB sources, then keeps subsequent progress
/// writes in the app-managed metadata directory so read-only sources are never modified.
public struct LayeredReaderProgressStore: ReaderProgressStore {
    private let managed: any ReaderProgressStore
    private let sources: [any GalleryStorageReader]

    public init(
        managed: any ReaderProgressStore,
        sources: [any GalleryStorageReader]
    ) {
        self.managed = managed
        self.sources = sources
    }

    public func loadProgress(gallery: Gallery) async throws -> SpiderInfo? {
        if let restored = try await managed.loadProgress(gallery: gallery) {
            return restored
        }
        for source in sources {
            let entries = try await source.list(in: .metadata)
            for descriptor in entries where descriptor.locator.path.filename
                .lowercased().hasSuffix(".ehviewer") {
                let data = try await source.read(descriptor.locator, range: nil)
                guard let value = String(data: data, encoding: .utf8),
                      let restored = try? SpiderInfo(serialized: value),
                      restored.gid == gallery.gid,
                      restored.token == gallery.token else {
                    continue
                }
                try? await managed.saveProgress(restored, gallery: gallery)
                return restored
            }
        }
        return nil
    }

    public func saveProgress(_ progress: SpiderInfo, gallery: Gallery) async throws {
        try await managed.saveProgress(progress, gallery: gallery)
    }
}
