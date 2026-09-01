import Domain
import Foundation

public struct SMBResourceEntry: Equatable, Sendable {
    /// Path relative to the root passed to `listFiles(relativeTo:)`.
    public var relativePath: String
    public var byteCount: Int64
    public var modifiedAt: Date?

    public init(relativePath: String, byteCount: Int64, modifiedAt: Date? = nil) {
        self.relativePath = relativePath
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
    }
}

/// Minimal transport surface required from either a native SMB client or Apple's File Provider.
/// Authentication and connection pooling remain implementation details of the transport.
public protocol SMBResourceTransport: Sendable {
    func listFiles(relativeTo root: String) async throws -> [SMBResourceEntry]
    func fileDescriptor(at relativePath: String) async throws -> SMBResourceEntry?
    func readFile(at relativePath: String, range: GalleryResourceReadRange?) async throws -> Data
}

/// Writable SMB surface used by connection tests, background commits and maintenance. Reads stay
/// on the smaller `SMBResourceTransport` contract so File Provider remains a valid alternative.
public protocol SMBMutableResourceTransport: SMBResourceTransport {
    func itemExists(at relativePath: String) async throws -> Bool
    func ensureDirectory(at relativePath: String) async throws
    func removeItem(at relativePath: String) async throws
    func moveItem(from sourcePath: String, to destinationPath: String) async throws
    func writeFile(_ data: Data, at relativePath: String) async throws
    func uploadFile(at localURL: URL, to relativePath: String) async throws
}

public struct SMBResourceRoots: Equatable, Sendable {
    public let originals: String
    public let thumbnails: String
    public let metadata: String

    public init(
        originals: String = "originals",
        thumbnails: String = "thumbnails",
        metadata: String = "metadata"
    ) throws {
        self.originals = try Self.validatedRoot(originals)
        self.thumbnails = try Self.validatedRoot(thumbnails)
        self.metadata = try Self.validatedRoot(metadata)
    }

    fileprivate func root(for namespace: GalleryResourceNamespace) -> String {
        switch namespace {
        case .original: originals
        case .thumbnail: thumbnails
        case .metadata: metadata
        }
    }

    private static func validatedRoot(_ value: String) throws -> String {
        guard !value.isEmpty else { return "" }
        return try GalleryResourcePath(value).value
    }
}

public struct SMBGalleryStorageReader: GalleryStorageReader {
    public let source: GalleryStorageSource

    private let transport: any SMBResourceTransport
    private let roots: SMBResourceRoots

    public init(
        profileID: String,
        transport: any SMBResourceTransport,
        roots: SMBResourceRoots
    ) {
        source = GalleryStorageSource(kind: .smb, identifier: profileID)
        self.transport = transport
        self.roots = roots
    }

    public func list(in namespace: GalleryResourceNamespace) async throws -> [GalleryResourceDescriptor] {
        let entries = try await transport.listFiles(relativeTo: roots.root(for: namespace))
        return entries.compactMap { entry in
            guard let path = try? GalleryResourcePath(entry.relativePath) else { return nil }
            return GalleryResourceDescriptor(
                locator: GalleryResourceLocator(namespace: namespace, path: path),
                byteCount: entry.byteCount,
                modifiedAt: entry.modifiedAt,
                contentType: DirectoryGalleryStorageReader.contentType(for: path.filename)
            )
        }.sorted {
            $0.locator.path.value.localizedStandardCompare($1.locator.path.value) == .orderedAscending
        }
    }

    public func descriptor(for locator: GalleryResourceLocator) async throws -> GalleryResourceDescriptor? {
        let transportPath = path(root: roots.root(for: locator.namespace), resource: locator.path)
        guard let entry = try await transport.fileDescriptor(at: transportPath) else {
            return nil
        }
        return GalleryResourceDescriptor(
            locator: locator,
            byteCount: entry.byteCount,
            modifiedAt: entry.modifiedAt,
            contentType: DirectoryGalleryStorageReader.contentType(for: locator.path.filename)
        )
    }

    public func read(_ locator: GalleryResourceLocator, range: GalleryResourceReadRange?) async throws -> Data {
        try await transport.readFile(
            at: path(root: roots.root(for: locator.namespace), resource: locator.path),
            range: range
        )
    }

    private func path(root: String, resource: GalleryResourcePath) -> String {
        root.isEmpty ? resource.value : "\(root)/\(resource.value)"
    }
}

/// Reads a user-selected SMB folder through Apple's Files/File Provider integration.
///
/// The bookmark itself is resolved by the application. This transport takes the resolved URL,
/// coordinates each read, and keeps the security-scoped lease no longer than the operation.
public actor FileProviderSMBTransport: SMBResourceTransport {
    private let rootURL: URL
    private let requiresSecurityScopedAccess: Bool

    public init(rootURL: URL, requiresSecurityScopedAccess: Bool = true) {
        self.rootURL = rootURL
        self.requiresSecurityScopedAccess = requiresSecurityScopedAccess
    }

    public func listFiles(relativeTo root: String) throws -> [SMBResourceEntry] {
        let directoryURL = try resolvedURL(for: root)
        return try coordinatedRead(at: directoryURL) { coordinatedURL in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: coordinatedURL.path, isDirectory: &isDirectory) else {
                return []
            }
            guard isDirectory.boolValue else { throw AppError.file(.invalidFormat) }

            let keys: Set<URLResourceKey> = [
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
                .contentModificationDateKey
            ]
            guard let enumerator = FileManager.default.enumerator(
                at: coordinatedURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                throw AppError.file(.notReadable)
            }

            var entries: [SMBResourceEntry] = []
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: keys),
                      values.isRegularFile == true,
                      values.isSymbolicLink != true,
                      let path = self.relativePath(of: fileURL, beneath: coordinatedURL),
                      (try? GalleryResourcePath(path)) != nil else {
                    continue
                }
                entries.append(
                    SMBResourceEntry(
                        relativePath: path,
                        byteCount: Int64(values.fileSize ?? 0),
                        modifiedAt: values.contentModificationDate
                    )
                )
            }
            return entries
        }
    }

    public func fileDescriptor(at relativePath: String) throws -> SMBResourceEntry? {
        let fileURL = try resolvedURL(for: relativePath)
        return try coordinatedRead(at: fileURL) { coordinatedURL in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: coordinatedURL.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                return nil
            }
            let values = try coordinatedURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
                .contentModificationDateKey
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return SMBResourceEntry(
                relativePath: relativePath,
                byteCount: Int64(values.fileSize ?? 0),
                modifiedAt: values.contentModificationDate
            )
        }
    }

    public func readFile(at relativePath: String, range: GalleryResourceReadRange?) throws -> Data {
        let fileURL = try resolvedURL(for: relativePath)
        return try coordinatedRead(at: fileURL) { coordinatedURL in
            guard FileManager.default.fileExists(atPath: coordinatedURL.path) else {
                throw AppError.file(.notFound)
            }
            do {
                let handle = try FileHandle(forReadingFrom: coordinatedURL)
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
    }

    private func resolvedURL(for relativePath: String) throws -> URL {
        let candidate: URL
        if relativePath.isEmpty {
            candidate = rootURL
        } else {
            let path = try GalleryResourcePath(relativePath)
            candidate = rootURL.appendingPathComponent(path.value)
        }

        let root = rootURL.standardizedFileURL
        let resolved = candidate.standardizedFileURL
        guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else {
            throw AppError.file(.invalidFormat)
        }
        return resolved
    }

    private func relativePath(of fileURL: URL, beneath directoryURL: URL) -> String? {
        let directoryPath = directoryURL.standardizedFileURL.resolvingSymlinksInPath().path
        let filePath = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        guard filePath.hasPrefix(directoryPath + "/") else { return nil }
        return String(filePath.dropFirst(directoryPath.count + 1))
    }

    private func coordinatedRead<T>(at url: URL, _ body: (URL) throws -> T) throws -> T {
        let hasAccess = !requiresSecurityScopedAccess || rootURL.startAccessingSecurityScopedResource()
        guard hasAccess else { throw AppError.permission(.fileAccess) }
        defer {
            if requiresSecurityScopedAccess {
                rootURL.stopAccessingSecurityScopedResource()
            }
        }

        let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedURL.path == resolvedRoot.path
                || resolvedURL.path.hasPrefix(resolvedRoot.path + "/") else {
            throw AppError.file(.invalidFormat)
        }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: resolvedURL, options: [], error: &coordinationError) { coordinatedURL in
            result = Result { try body(coordinatedURL) }
        }

        if coordinationError != nil {
            throw AppError.file(.notReadable)
        }
        guard let result else { throw AppError.file(.notReadable) }
        return try result.get()
    }
}
