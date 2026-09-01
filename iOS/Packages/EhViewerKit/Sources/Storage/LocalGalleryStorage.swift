import Domain
import Foundation

public enum LocalGalleryStorageFormat: String, CaseIterable, Codable, Equatable, Sendable {
    case directory
    case zip
    case cbz
    case rar
    case cbr
    case sevenZip

    public var fileExtensions: [String] {
        switch self {
        case .directory: []
        case .zip: ["zip"]
        case .cbz: ["cbz"]
        case .rar: ["rar"]
        case .cbr: ["cbr"]
        case .sevenZip: ["7z"]
        }
    }
}

public struct LocalGalleryStorageDocument: Codable, Equatable, Hashable, Sendable {
    public let url: URL
    public let fileName: String
    public let format: LocalGalleryStorageFormat

    public init(url: URL, fileName: String, format: LocalGalleryStorageFormat) {
        self.url = url
        self.fileName = fileName
        self.format = format
    }
}

/// Owns security-scoped import, managed copies and construction of local page sources.
public actor ManagedLocalGalleryStorage {
    private let rootURL: URL
    private let fileManager: FileManager

    public init(rootURL: URL, fileManager: FileManager = .default) throws {
        self.rootURL = rootURL.standardizedFileURL
        self.fileManager = fileManager
        do {
            try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    public func documents() -> [LocalGalleryStorageDocument] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { try? inspect($0) }.sorted(by: Self.naturalOrder)
    }

    public func importDocument(from sourceURL: URL) async throws -> LocalGalleryStorageDocument {
        let didStartAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let source = try inspect(sourceURL)
        let destination = uniqueDestination(for: source)
        do {
            try fileManager.copyItem(at: sourceURL, to: destination)
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch {
            throw AppError.file(.notWritable)
        }

        do {
            let imported = try inspect(destination)
            _ = try await makePageBridge(for: imported, validatesFirstPage: true)
            return imported
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    public func delete(_ document: LocalGalleryStorageDocument) throws {
        let candidate = document.url.standardizedFileURL.resolvingSymlinksInPath()
        let root = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.deletingLastPathComponent().path == root.path else {
            throw AppError.permission(.fileAccess)
        }
        do {
            try fileManager.removeItem(at: candidate)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            throw AppError.file(.notFound)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    public func makePageBridge(
        for document: LocalGalleryStorageDocument,
        validatesFirstPage: Bool = false
    ) async throws -> LocalGalleryPageBridge {
        let candidate = document.url.standardizedFileURL.resolvingSymlinksInPath()
        let root = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.deletingLastPathComponent().path == root.path else {
            throw AppError.permission(.fileAccess)
        }
        let reader: any GalleryStorageReader
        let origin: ReaderPageOrigin
        switch document.format {
        case .directory:
            let partitionedOriginals = document.url.appendingPathComponent("originals", isDirectory: true)
            var isDirectory: ObjCBool = false
            let originals = fileManager.fileExists(
                atPath: partitionedOriginals.path,
                isDirectory: &isDirectory
            ) && isDirectory.boolValue ? partitionedOriginals : document.url
            reader = DirectoryGalleryStorageReader(
                source: GalleryStorageSource(kind: .localDirectory, identifier: document.url.path),
                roots: GalleryDirectoryRoots(
                    originals: originals,
                    thumbnails: document.url.appendingPathComponent("thumbnails", isDirectory: true),
                    metadata: document.url.appendingPathComponent("metadata", isDirectory: true)
                )
            )
            origin = .downloadDirectory
        case .zip, .cbz:
            let container: ZIPArchiveContainer
            do {
                container = try ZIPArchiveContainer(url: document.url)
            } catch let error as AppError {
                throw Self.normalizedArchiveError(error)
            } catch {
                throw AppError.file(.corrupt)
            }
            reader = ArchiveGalleryStorageReader(
                identifier: document.url.path,
                container: container,
                layout: try ArchiveResourceLayout(includesLegacyNestedFiles: true)
            )
            origin = .archive
        case .rar, .cbr:
            let container = try LibArchiveContainer(url: document.url)
            reader = ArchiveGalleryStorageReader(
                identifier: document.url.path,
                container: container,
                layout: try ArchiveResourceLayout(includesLegacyNestedFiles: true)
            )
            origin = .archive
        case .sevenZip:
            let container = try SevenZipArchiveContainer(url: document.url)
            reader = ArchiveGalleryStorageReader(
                identifier: document.url.path,
                container: container,
                layout: try ArchiveResourceLayout(includesLegacyNestedFiles: true)
            )
            origin = .archive
        }

        let entries: [GalleryResourceDescriptor]
        do {
            entries = try await reader.list(in: .original)
                .filter(Self.isReadableImageEntry)
                .sorted(by: Self.naturalEntryOrder)
        } catch let error as AppError {
            throw Self.normalizedArchiveError(error)
        } catch {
            throw AppError.file(.corrupt)
        }
        guard !entries.isEmpty else { throw AppError.file(.emptyArchive) }

        let bridge = LocalGalleryPageBridge(reader: reader, entries: entries, origin: origin)
        if validatesFirstPage {
            let first = try await bridge.readPage(at: 0)
            guard Self.isLikelyImage(first.data) else { throw AppError.file(.corrupt) }
        }
        return bridge
    }

    private func inspect(_ url: URL) throws -> LocalGalleryStorageDocument {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw AppError.file(.notFound)
        }
        guard fileManager.isReadableFile(atPath: url.path) else {
            throw AppError.file(.notReadable)
        }

        let format: LocalGalleryStorageFormat
        if isDirectory.boolValue {
            format = .directory
        } else {
            let ext = url.pathExtension.lowercased()
            guard let detected = LocalGalleryStorageFormat.allCases.first(where: {
                $0.fileExtensions.contains(ext)
            }) else {
                throw AppError.unsupported(.archiveFormat)
            }
            format = detected
        }
        return LocalGalleryStorageDocument(
            url: url.standardizedFileURL,
            fileName: url.lastPathComponent.isEmpty ? "未命名本地图库" : url.lastPathComponent,
            format: format
        )
    }

    private func uniqueDestination(for document: LocalGalleryStorageDocument) -> URL {
        let isDirectory = document.format == .directory
        let base = rootURL.appendingPathComponent(document.fileName, isDirectory: isDirectory)
        guard !fileManager.fileExists(atPath: base.path) else {
            let ext = base.pathExtension
            let stem = base.deletingPathExtension().lastPathComponent
            var index = 2
            while true {
                let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
                let candidate = rootURL.appendingPathComponent(name, isDirectory: isDirectory)
                if !fileManager.fileExists(atPath: candidate.path) { return candidate }
                index += 1
            }
        }
        return base
    }

    private static func isReadableImageEntry(_ descriptor: GalleryResourceDescriptor) -> Bool {
        let components = descriptor.locator.path.value.split(separator: "/")
        guard !components.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) else {
            return false
        }
        if let first = components.first?.lowercased(),
           first == "thumbnails" || first == "metadata" {
            return false
        }
        return switch URL(fileURLWithPath: descriptor.locator.path.filename).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif": true
        default: false
        }
    }

    private static func naturalOrder(
        _ lhs: LocalGalleryStorageDocument,
        _ rhs: LocalGalleryStorageDocument
    ) -> Bool {
        lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
    }

    private static func naturalEntryOrder(
        _ lhs: GalleryResourceDescriptor,
        _ rhs: GalleryResourceDescriptor
    ) -> Bool {
        lhs.locator.path.value.localizedStandardCompare(rhs.locator.path.value) == .orderedAscending
    }

    private static func normalizedArchiveError(_ error: AppError) -> AppError {
        switch error {
        case .file(.notFound), .file(.notReadable), .file(.encryptedArchive), .permission:
            error
        case .unsupported(.archiveFormat):
            error
        default:
            .file(.corrupt)
        }
    }

    private static func isLikelyImage(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(16))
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
}

/// A local gallery participates in the same ReaderSession state machine as network galleries.
/// Cache hits read the source directly; forced retries re-read the same entry through the network port.
public actor LocalGalleryPageBridge: ReaderPageStore, ReaderPageNetwork {
    private let reader: any GalleryStorageReader
    private let entries: [GalleryResourceDescriptor]
    private let origin: ReaderPageOrigin

    public init(
        reader: any GalleryStorageReader,
        entries: [GalleryResourceDescriptor],
        origin: ReaderPageOrigin
    ) {
        self.reader = reader
        self.entries = entries
        self.origin = origin
    }

    public nonisolated var pageCount: Int { entries.count }

    public func readPage(at index: Int) async throws -> ReaderPageContent {
        guard entries.indices.contains(index) else { throw AppError.file(.notFound) }
        let descriptor = entries[index]
        do {
            let data = try await reader.read(descriptor.locator, range: nil)
            guard Self.isLikelyImage(data) else { throw AppError.file(.corrupt) }
            return ReaderPageContent(
                data: data,
                contentType: descriptor.contentType,
                fileExtension: URL(fileURLWithPath: descriptor.locator.path.filename).pathExtension,
                origin: origin
            )
        } catch let error as AppError {
            if error == .file(.invalidFormat) { throw AppError.file(.corrupt) }
            throw error
        } catch {
            throw AppError.file(.corrupt)
        }
    }

    public func loadPage(gallery _: Gallery, index: Int) async throws -> ReaderPageContent? {
        try await readPage(at: index)
    }

    public func storePage(
        gallery _: Gallery,
        index _: Int,
        payload: ReaderPagePayload
    ) -> ReaderPageContent {
        ReaderPageContent(
            data: payload.data,
            contentType: payload.contentType,
            fileExtension: payload.fileExtension,
            origin: origin
        )
    }

    public func removePage(gallery _: Gallery, index _: Int) {}

    public func fetchTokenPage(gallery _: Gallery, previewPage _: Int) -> ReaderTokenPage {
        ReaderTokenPage(
            pageCount: entries.count,
            previewPageCount: 1,
            previewPerPage: max(1, entries.count),
            pageTokens: Dictionary(uniqueKeysWithValues: entries.indices.map { ($0, String($0)) })
        )
    }

    public func resolvePage(
        gallery _: Gallery,
        index: Int,
        pageToken _: String,
        previousPageToken _: String?,
        showKey _: String?,
        forceHTML _: Bool,
        prefersOriginal _: Bool
    ) throws -> ReaderResolvedPage {
        guard entries.indices.contains(index) else { throw AppError.file(.notFound) }
        return ReaderResolvedPage(
            imageURL: "ehviewer-local://page/\(index)",
            refererURL: "ehviewer-local://gallery"
        )
    }

    public func downloadPage(
        _ page: ReaderResolvedPage,
        progress: @escaping @Sendable (ReaderDownloadProgress) async -> Void
    ) async throws -> ReaderPagePayload {
        guard let url = URL(string: page.imageURL),
              let index = Int(url.lastPathComponent) else {
            throw AppError.file(.invalidFormat)
        }
        let content = try await readPage(at: index)
        await progress(ReaderDownloadProgress(
            receivedBytes: Int64(content.data.count),
            totalBytes: Int64(content.data.count)
        ))
        return ReaderPagePayload(
            data: content.data,
            contentType: content.contentType,
            fileExtension: content.fileExtension
        )
    }

    private static func isLikelyImage(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(16))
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
}
