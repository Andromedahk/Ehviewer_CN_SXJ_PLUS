import Domain
import Foundation

/// Platform paths stay inside Storage. Domain and feature modules only see opaque source IDs and
/// validated relative resource paths.
public struct GalleryDirectoryRoots: Sendable {
    public var originals: URL
    public var thumbnails: URL
    public var metadata: URL

    public init(originals: URL, thumbnails: URL, metadata: URL) {
        self.originals = originals
        self.thumbnails = thumbnails
        self.metadata = metadata
    }

    public init(partitionedRoot root: URL) {
        originals = root.appendingPathComponent("originals", isDirectory: true)
        thumbnails = root.appendingPathComponent("thumbnails", isDirectory: true)
        metadata = root.appendingPathComponent("metadata", isDirectory: true)
    }

    fileprivate func url(for namespace: GalleryResourceNamespace) -> URL {
        switch namespace {
        case .original: originals
        case .thumbnail: thumbnails
        case .metadata: metadata
        }
    }
}

public actor DirectoryGalleryStorageReader: GalleryStorageReader {
    public nonisolated let source: GalleryStorageSource

    private let roots: GalleryDirectoryRoots

    public init(source: GalleryStorageSource, roots: GalleryDirectoryRoots) {
        self.source = source
        self.roots = roots
    }

    public func list(in namespace: GalleryResourceNamespace) throws -> [GalleryResourceDescriptor] {
        let root = roots.url(for: namespace)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
            return []
        }
        guard isDirectory.boolValue else {
            throw AppError.file(.invalidFormat)
        }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            throw AppError.file(.notReadable)
        }

        var descriptors: [GalleryResourceDescriptor] = []
        for case let fileURL as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try fileURL.resourceValues(forKeys: keys)
            } catch {
                continue
            }
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                continue
            }
            guard let safeURL = try? validatedURL(fileURL, beneath: root),
                  let relativePath = relativePath(of: safeURL, beneath: root),
                  let path = try? GalleryResourcePath(relativePath) else {
                continue
            }
            descriptors.append(
                GalleryResourceDescriptor(
                    locator: GalleryResourceLocator(namespace: namespace, path: path),
                    byteCount: Int64(values.fileSize ?? 0),
                    modifiedAt: values.contentModificationDate,
                    contentType: Self.contentType(for: path.filename)
                )
            )
        }

        return descriptors.sorted {
            $0.locator.path.value.localizedStandardCompare($1.locator.path.value) == .orderedAscending
        }
    }

    public func descriptor(for locator: GalleryResourceLocator) throws -> GalleryResourceDescriptor? {
        let root = roots.url(for: locator.namespace)
        let fileURL = try validatedURL(
            root.appendingPathComponent(locator.path.value, isDirectory: false),
            beneath: root
        )
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }

        let values = try fileURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            return nil
        }
        return GalleryResourceDescriptor(
            locator: locator,
            byteCount: Int64(values.fileSize ?? 0),
            modifiedAt: values.contentModificationDate,
            contentType: Self.contentType(for: locator.path.filename)
        )
    }

    public func read(
        _ locator: GalleryResourceLocator,
        range: GalleryResourceReadRange? = nil
    ) throws -> Data {
        let root = roots.url(for: locator.namespace)
        let fileURL = try validatedURL(
            root.appendingPathComponent(locator.path.value, isDirectory: false),
            beneath: root
        )
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw AppError.file(.notFound)
        }

        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            if let range {
                try handle.seek(toOffset: UInt64(range.offset))
                return try handle.read(upToCount: range.length) ?? Data()
            }
            return try handle.readToEnd() ?? Data()
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.notReadable)
        }
    }

    private func validatedURL(_ candidate: URL, beneath root: URL) throws -> URL {
        let standardizedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let standardizedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = standardizedRoot.path
        let candidatePath = standardizedCandidate.path
        guard candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/") else {
            throw AppError.file(.invalidFormat)
        }
        return standardizedCandidate
    }

    private func relativePath(of fileURL: URL, beneath root: URL) -> String? {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let filePath = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard filePath.hasPrefix(rootPath + "/") else { return nil }
        return String(filePath.dropFirst(rootPath.count + 1))
    }

    static func contentType(for filename: String) -> String? {
        switch URL(fileURLWithPath: filename).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic", "heif": "image/heic"
        case "avif": "image/avif"
        case "json": "application/json"
        case "plist": "application/x-plist"
        case "ehviewer": "application/x-ehviewer-metadata"
        default: nil
        }
    }
}

public struct LocalDirectoryGalleryStorageReader: GalleryStorageReader {
    public let source: GalleryStorageSource
    private let reader: DirectoryGalleryStorageReader

    public init(identifier: String, roots: GalleryDirectoryRoots) {
        source = GalleryStorageSource(kind: .localDirectory, identifier: identifier)
        reader = DirectoryGalleryStorageReader(source: source, roots: roots)
    }

    public init(identifier: String, partitionedRoot: URL) {
        self.init(identifier: identifier, roots: GalleryDirectoryRoots(partitionedRoot: partitionedRoot))
    }

    public func list(in namespace: GalleryResourceNamespace) async throws -> [GalleryResourceDescriptor] {
        try await reader.list(in: namespace)
    }

    public func descriptor(for locator: GalleryResourceLocator) async throws -> GalleryResourceDescriptor? {
        try await reader.descriptor(for: locator)
    }

    public func read(_ locator: GalleryResourceLocator, range: GalleryResourceReadRange?) async throws -> Data {
        try await reader.read(locator, range: range)
    }
}

public struct CacheGalleryStorageReader: GalleryStorageReader {
    public let source: GalleryStorageSource
    private let reader: DirectoryGalleryStorageReader

    public init(identifier: String, roots: GalleryDirectoryRoots) {
        source = GalleryStorageSource(kind: .cache, identifier: identifier)
        reader = DirectoryGalleryStorageReader(source: source, roots: roots)
    }

    public init(identifier: String, partitionedRoot: URL) {
        self.init(identifier: identifier, roots: GalleryDirectoryRoots(partitionedRoot: partitionedRoot))
    }

    public func list(in namespace: GalleryResourceNamespace) async throws -> [GalleryResourceDescriptor] {
        try await reader.list(in: namespace)
    }

    public func descriptor(for locator: GalleryResourceLocator) async throws -> GalleryResourceDescriptor? {
        try await reader.descriptor(for: locator)
    }

    public func read(_ locator: GalleryResourceLocator, range: GalleryResourceReadRange?) async throws -> Data {
        try await reader.read(locator, range: range)
    }
}

public struct DownloadDirectoryGalleryStorageReader: GalleryStorageReader {
    public let source: GalleryStorageSource
    private let reader: DirectoryGalleryStorageReader

    /// The three roots are intentionally independent. A migrated download can retain local
    /// metadata and thumbnails while its original pages live elsewhere.
    public init(identifier: String, roots: GalleryDirectoryRoots) {
        source = GalleryStorageSource(kind: .downloadDirectory, identifier: identifier)
        reader = DirectoryGalleryStorageReader(source: source, roots: roots)
    }

    public init(identifier: String, partitionedRoot: URL) {
        self.init(identifier: identifier, roots: GalleryDirectoryRoots(partitionedRoot: partitionedRoot))
    }

    public func list(in namespace: GalleryResourceNamespace) async throws -> [GalleryResourceDescriptor] {
        try await reader.list(in: namespace)
    }

    public func descriptor(for locator: GalleryResourceLocator) async throws -> GalleryResourceDescriptor? {
        try await reader.descriptor(for: locator)
    }

    public func read(_ locator: GalleryResourceLocator, range: GalleryResourceReadRange?) async throws -> Data {
        try await reader.read(locator, range: range)
    }
}
