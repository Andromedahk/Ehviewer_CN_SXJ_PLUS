import Domain
import Foundation
import ReaderCore
import Storage

actor LocalGalleryLibraryAdapter: LocalGalleryLibrary {
    private let storage: ManagedLocalGalleryStorage
    private let readerPipeline: ReaderPipeline
    private let progressStore: any ReaderProgressStore

    init(
        storage: ManagedLocalGalleryStorage,
        readerPipeline: ReaderPipeline,
        progressStore: any ReaderProgressStore
    ) {
        self.storage = storage
        self.readerPipeline = readerPipeline
        self.progressStore = progressStore
    }

    func documents() async -> [ArchiveDocument] {
        await storage.documents().compactMap(Self.archiveDocument)
    }

    func importDocument(from sourceURL: URL) async throws -> ArchiveDocument {
        let imported = try await storage.importDocument(from: sourceURL)
        guard let document = Self.archiveDocument(imported) else {
            throw AppError.unsupported(.archiveFormat)
        }
        return document
    }

    func delete(_ document: ArchiveDocument) async throws {
        guard let storageDocument = Self.storageDocument(document) else {
            throw AppError.unsupported(.archiveFormat)
        }
        try await storage.delete(storageDocument)
    }

    func open(_ document: ArchiveDocument) async throws -> LocalGalleryReader {
        guard let storageDocument = Self.storageDocument(document) else {
            throw AppError.unsupported(.archiveFormat)
        }
        let bridge = try await storage.makePageBridge(for: storageDocument)
        let pageCount = bridge.pageCount
        guard pageCount > 0 else { throw AppError.file(.emptyArchive) }

        let identifier = Self.stableIdentifier(for: document)
        var gallery = Gallery(gid: identifier)
        gallery.token = String(identifier, radix: 16)
        gallery.title = document.url.deletingPathExtension().lastPathComponent
        gallery.pages = pageCount
        let session = try await readerPipeline.makeSession(
            for: gallery,
            pageNetwork: bridge,
            pageStore: bridge,
            progressStore: progressStore,
            allowsDownloadSynchronization: false
        )
        return LocalGalleryReader(gallery: gallery, session: session)
    }

    private static func archiveDocument(
        _ document: LocalGalleryStorageDocument
    ) -> ArchiveDocument? {
        guard let format = ArchiveFormat(rawValue: document.format.rawValue) else { return nil }
        return ArchiveDocument(url: document.url, fileName: document.fileName, format: format)
    }

    private static func storageDocument(
        _ document: ArchiveDocument
    ) -> LocalGalleryStorageDocument? {
        guard let format = LocalGalleryStorageFormat(rawValue: document.format.rawValue) else {
            return nil
        }
        return LocalGalleryStorageDocument(
            url: document.url,
            fileName: document.fileName,
            format: format
        )
    }

    private static func stableIdentifier(for document: ArchiveDocument) -> Int64 {
        let values = try? document.url.resourceValues(forKeys: [
            .fileSizeKey,
            .contentModificationDateKey
        ])
        let identity = [
            document.format.rawValue,
            document.fileName,
            String(values?.fileSize ?? -1),
            String(values?.contentModificationDate?.timeIntervalSince1970.bitPattern ?? 0)
        ].joined(separator: "\0")
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in identity.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int64(bitPattern: (hash & 0x1FFF_FFFF_FFFF_FFFF) | 0x6000_0000_0000_0000)
    }
}
