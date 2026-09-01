import Domain
import Foundation

/// Archive formats accepted by the Files importer and the document-open entry point.
public enum ArchiveFormat: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case directory
    case zip
    case cbz
    case rar
    case cbr
    case sevenZip

    public var title: String {
        switch self {
        case .directory: "文件夹"
        case .zip: "ZIP"
        case .cbz: "CBZ"
        case .rar: "RAR"
        case .cbr: "CBR"
        case .sevenZip: "7z"
        }
    }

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

public struct ArchiveDocument: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let url: URL
    public let fileName: String
    public let format: ArchiveFormat

    public var id: String { url.standardizedFileURL.path }

    public init(url: URL, fileName: String, format: ArchiveFormat) {
        self.url = url
        self.fileName = fileName
        self.format = format
    }
}

public enum ArchiveReaderError: Error, Equatable, Sendable {
    case unsupportedFormat
    case notFound
    case notReadable
    case destinationUnavailable
    case copyFailed
}

/// Lightweight inspection and copy boundary for local archives and image folders.
/// Concrete page extraction is supplied through `LocalGalleryLibrary` at the AppShell boundary.
public enum ArchiveReader {
    public static func format(for url: URL) -> ArchiveFormat? {
        let ext = url.pathExtension.lowercased()
        return ArchiveFormat.allCases.first { $0.fileExtensions.contains(ext) }
    }

    public static func inspect(_ url: URL, fileManager: FileManager = .default) throws -> ArchiveDocument {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ArchiveReaderError.notFound
        }
        let documentFormat: ArchiveFormat
        if isDirectory.boolValue {
            documentFormat = .directory
        } else if let detected = Self.format(for: url) {
            documentFormat = detected
        } else {
            throw ArchiveReaderError.unsupportedFormat
        }
        guard fileManager.isReadableFile(atPath: url.path) else { throw ArchiveReaderError.notReadable }
        return ArchiveDocument(
            url: url,
            fileName: url.lastPathComponent.isEmpty ? "未命名本地图库" : url.lastPathComponent,
            format: documentFormat
        )
    }

    public static func documents(
        in directory: URL,
        fileManager: FileManager = .default
    ) -> [ArchiveDocument] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls
            .compactMap { try? inspect($0, fileManager: fileManager) }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    /// Copies a security-scoped Files document into the app-managed directory.
    public static func importDocument(
        from sourceURL: URL,
        destinationDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> ArchiveDocument {
        let didStartAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let source = try inspect(sourceURL, fileManager: fileManager)
        guard fileManager.createDirectoryIfNeeded(at: destinationDirectory) else {
            throw ArchiveReaderError.destinationUnavailable
        }

        let destinationURL = uniqueDestinationURL(
            for: source.fileName,
            in: destinationDirectory,
            isDirectory: source.format == .directory,
            fileManager: fileManager
        )
        do {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            throw ArchiveReaderError.copyFailed
        }
        return try inspect(destinationURL, fileManager: fileManager)
    }

    private static func uniqueDestinationURL(
        for fileName: String,
        in directory: URL,
        isDirectory: Bool,
        fileManager: FileManager
    ) -> URL {
        let base = directory.appendingPathComponent(fileName, isDirectory: isDirectory)
        guard fileManager.fileExists(atPath: base.path) else { return base }

        let ext = base.pathExtension
        let stem = base.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: isDirectory)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }
}

public struct LocalGalleryReader: Sendable {
    public let gallery: Gallery
    public let session: ReaderSession

    public init(gallery: Gallery, session: ReaderSession) {
        self.gallery = gallery
        self.session = session
    }
}

/// App-facing boundary for app-managed folders and comic archives. The concrete implementation
/// lives in AppShell so Features never imports Storage or an archive decoding library.
public protocol LocalGalleryLibrary: Sendable {
    func documents() async -> [ArchiveDocument]
    func importDocument(from sourceURL: URL) async throws -> ArchiveDocument
    func delete(_ document: ArchiveDocument) async throws
    func open(_ document: ArchiveDocument) async throws -> LocalGalleryReader
}

private extension FileManager {
    func createDirectoryIfNeeded(at url: URL) -> Bool {
        do {
            try createDirectory(at: url, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }
}
