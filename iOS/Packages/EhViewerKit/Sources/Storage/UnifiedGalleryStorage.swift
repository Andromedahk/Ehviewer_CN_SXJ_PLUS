import Domain
import Foundation

/// Routes all storage reads through one registry while keeping concrete readers replaceable.
public actor UnifiedGalleryStorage: GalleryStorage {
    private var readers: [GalleryStorageSource: any GalleryStorageReader] = [:]

    public init(readers: [any GalleryStorageReader] = []) {
        for reader in readers {
            self.readers[reader.source] = reader
        }
    }

    public func register(_ reader: any GalleryStorageReader) {
        readers[reader.source] = reader
    }

    public func unregister(_ source: GalleryStorageSource) {
        readers.removeValue(forKey: source)
    }

    public func contains(_ source: GalleryStorageSource) -> Bool {
        readers[source] != nil
    }

    public func list(
        in namespace: GalleryResourceNamespace,
        from source: GalleryStorageSource
    ) async throws -> [GalleryResourceDescriptor] {
        try await reader(for: source).list(in: namespace)
    }

    public func descriptor(
        for locator: GalleryResourceLocator,
        from source: GalleryStorageSource
    ) async throws -> GalleryResourceDescriptor? {
        try await reader(for: source).descriptor(for: locator)
    }

    public func read(
        _ locator: GalleryResourceLocator,
        from source: GalleryStorageSource,
        range: GalleryResourceReadRange? = nil
    ) async throws -> Data {
        try await reader(for: source).read(locator, range: range)
    }

    private func reader(for source: GalleryStorageSource) throws -> any GalleryStorageReader {
        guard let reader = readers[source] else {
            throw AppError.file(.notFound)
        }
        return reader
    }
}

/// Combines namespace-specific readers into one logical source.
///
/// This is the bridge for arrangements such as originals on SMB, thumbnails in cache and
/// `.ehviewer` metadata in Application Support.
public struct SplitGalleryStorageReader: GalleryStorageReader {
    public let source: GalleryStorageSource

    private let originals: any GalleryStorageReader
    private let thumbnails: any GalleryStorageReader
    private let metadata: any GalleryStorageReader

    public init(
        source: GalleryStorageSource,
        originals: any GalleryStorageReader,
        thumbnails: any GalleryStorageReader,
        metadata: any GalleryStorageReader
    ) {
        self.source = source
        self.originals = originals
        self.thumbnails = thumbnails
        self.metadata = metadata
    }

    public func list(in namespace: GalleryResourceNamespace) async throws -> [GalleryResourceDescriptor] {
        try await reader(for: namespace).list(in: namespace)
    }

    public func descriptor(for locator: GalleryResourceLocator) async throws -> GalleryResourceDescriptor? {
        try await reader(for: locator.namespace).descriptor(for: locator)
    }

    public func read(_ locator: GalleryResourceLocator, range: GalleryResourceReadRange?) async throws -> Data {
        try await reader(for: locator.namespace).read(locator, range: range)
    }

    private func reader(for namespace: GalleryResourceNamespace) -> any GalleryStorageReader {
        switch namespace {
        case .original: originals
        case .thumbnail: thumbnails
        case .metadata: metadata
        }
    }
}
