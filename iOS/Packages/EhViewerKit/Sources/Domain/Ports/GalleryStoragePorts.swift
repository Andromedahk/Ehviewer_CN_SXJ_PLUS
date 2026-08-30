import Foundation

/// A stable category for gallery bytes. Callers never need to know which directory or remote
/// share contains a category, so originals, generated thumbnails and metadata can move
/// independently.
public enum GalleryResourceNamespace: String, CaseIterable, Codable, Hashable, Sendable {
    case original
    case thumbnail
    case metadata
}

public enum GalleryStorageKind: String, Codable, Hashable, Sendable {
    case localDirectory
    case cache
    case downloadDirectory
    case archive
    case smb
}

/// An opaque identity for one storage location.
///
/// `identifier` is persisted by the application (for example a download binding or SMB profile
/// ID). It must not contain a password or a user-visible absolute path.
public struct GalleryStorageSource: Codable, Hashable, Sendable {
    public var kind: GalleryStorageKind
    public var identifier: String

    public init(kind: GalleryStorageKind, identifier: String) {
        self.kind = kind
        self.identifier = identifier
    }
}

public enum GalleryResourcePathError: Error, Equatable, Sendable {
    case empty
    case absolute
    case traversal
    case invalidCharacter
}

/// A validated, portable path relative to a resource namespace.
///
/// Backslashes are normalized so an archive made on Windows cannot bypass the same traversal
/// checks used by local files and SMB paths.
public struct GalleryResourcePath: Codable, Hashable, Sendable, CustomStringConvertible {
    public let value: String

    public init(_ rawValue: String) throws {
        guard !rawValue.contains("\0") else {
            throw GalleryResourcePathError.invalidCharacter
        }

        let normalized = rawValue.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.isEmpty else {
            throw GalleryResourcePathError.empty
        }
        guard !normalized.hasPrefix("/"), !normalized.hasPrefix("~") else {
            throw GalleryResourcePathError.absolute
        }

        var components: [Substring] = []
        for component in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." {
                continue
            }
            guard component != ".." else {
                throw GalleryResourcePathError.traversal
            }
            components.append(component)
        }

        guard !components.isEmpty else {
            throw GalleryResourcePathError.empty
        }
        value = components.joined(separator: "/")
    }

    public var description: String { value }
    public var filename: String { value.split(separator: "/").last.map(String.init) ?? value }

    public func appending(_ path: GalleryResourcePath) throws -> GalleryResourcePath {
        try GalleryResourcePath("\(value)/\(path.value)")
    }

    private enum CodingKeys: String, CodingKey {
        case value
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(container.decode(String.self, forKey: .value))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
    }
}

public struct GalleryResourceLocator: Codable, Hashable, Sendable {
    public var namespace: GalleryResourceNamespace
    public var path: GalleryResourcePath

    public init(namespace: GalleryResourceNamespace, path: GalleryResourcePath) {
        self.namespace = namespace
        self.path = path
    }
}

public struct GalleryResourceDescriptor: Codable, Equatable, Sendable {
    public var locator: GalleryResourceLocator
    public var byteCount: Int64
    public var modifiedAt: Date?
    public var contentType: String?

    public init(
        locator: GalleryResourceLocator,
        byteCount: Int64,
        modifiedAt: Date? = nil,
        contentType: String? = nil
    ) {
        self.locator = locator
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
        self.contentType = contentType
    }
}

public enum GalleryResourceReadRangeError: Error, Equatable, Sendable {
    case negativeOffset
    case emptyLength
}

public struct GalleryResourceReadRange: Codable, Equatable, Sendable {
    public let offset: Int64
    public let length: Int

    public init(offset: Int64, length: Int) throws {
        guard offset >= 0 else { throw GalleryResourceReadRangeError.negativeOffset }
        guard length > 0 else { throw GalleryResourceReadRangeError.emptyLength }
        self.offset = offset
        self.length = length
    }

    private enum CodingKeys: String, CodingKey {
        case offset
        case length
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            offset: container.decode(Int64.self, forKey: .offset),
            length: container.decode(Int.self, forKey: .length)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(offset, forKey: .offset)
        try container.encode(length, forKey: .length)
    }
}

/// A reader bound to exactly one local, cached, downloaded, archived or SMB source.
public protocol GalleryStorageReader: Sendable {
    var source: GalleryStorageSource { get }

    func list(in namespace: GalleryResourceNamespace) async throws -> [GalleryResourceDescriptor]
    func descriptor(for locator: GalleryResourceLocator) async throws -> GalleryResourceDescriptor?
    func read(
        _ locator: GalleryResourceLocator,
        range: GalleryResourceReadRange?
    ) async throws -> Data
}

/// The application-wide routing boundary used by reader, download and metadata features.
public protocol GalleryStorage: Sendable {
    func list(
        in namespace: GalleryResourceNamespace,
        from source: GalleryStorageSource
    ) async throws -> [GalleryResourceDescriptor]

    func descriptor(
        for locator: GalleryResourceLocator,
        from source: GalleryStorageSource
    ) async throws -> GalleryResourceDescriptor?

    func read(
        _ locator: GalleryResourceLocator,
        from source: GalleryStorageSource,
        range: GalleryResourceReadRange?
    ) async throws -> Data
}
