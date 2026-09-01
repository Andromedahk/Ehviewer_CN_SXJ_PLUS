import Domain
import Foundation
import zlib

public struct ArchiveResourceEntry: Equatable, Sendable {
    public var path: String
    public var uncompressedByteCount: Int64
    public var modifiedAt: Date?

    public init(path: String, uncompressedByteCount: Int64, modifiedAt: Date? = nil) {
        self.path = path
        self.uncompressedByteCount = uncompressedByteCount
        self.modifiedAt = modifiedAt
    }
}

/// Container-specific decoding is kept behind this interface so ZIP/CBZ, RAR/CBR and 7z share
/// the same reader-facing contract.
public protocol ArchiveContainerReading: Sendable {
    func entries() async throws -> [ArchiveResourceEntry]
    func readEntry(at path: String) async throws -> Data
}

public struct ArchiveResourceLayout: Equatable, Sendable {
    public let originalsRoot: String
    public let thumbnailsRoot: String
    public let metadataRoot: String
    public let includesLegacyRootFiles: Bool
    public let includesLegacyNestedFiles: Bool

    public init(
        originalsRoot: String = "originals",
        thumbnailsRoot: String = "thumbnails",
        metadataRoot: String = "metadata",
        includesLegacyRootFiles: Bool = true,
        includesLegacyNestedFiles: Bool = false
    ) throws {
        self.originalsRoot = try Self.validatedRoot(originalsRoot)
        self.thumbnailsRoot = try Self.validatedRoot(thumbnailsRoot)
        self.metadataRoot = try Self.validatedRoot(metadataRoot)
        self.includesLegacyRootFiles = includesLegacyRootFiles
        self.includesLegacyNestedFiles = includesLegacyNestedFiles
    }

    private static func validatedRoot(_ root: String) throws -> String {
        guard !root.isEmpty else { return "" }
        return try GalleryResourcePath(root).value
    }
}

public actor ArchiveGalleryStorageReader: GalleryStorageReader {
    public nonisolated let source: GalleryStorageSource

    private let container: any ArchiveContainerReading
    private let layout: ArchiveResourceLayout

    public init(
        identifier: String,
        container: any ArchiveContainerReading,
        layout: ArchiveResourceLayout
    ) {
        source = GalleryStorageSource(kind: .archive, identifier: identifier)
        self.container = container
        self.layout = layout
    }

    public func list(in namespace: GalleryResourceNamespace) async throws -> [GalleryResourceDescriptor] {
        let entries = try await container.entries()
        return entries.compactMap { entry in
            guard let location = location(for: entry.path), location.namespace == namespace else {
                return nil
            }
            return GalleryResourceDescriptor(
                locator: location,
                byteCount: entry.uncompressedByteCount,
                modifiedAt: entry.modifiedAt,
                contentType: DirectoryGalleryStorageReader.contentType(for: location.path.filename)
            )
        }.sorted {
            $0.locator.path.value.localizedStandardCompare($1.locator.path.value) == .orderedAscending
        }
    }

    public func descriptor(for locator: GalleryResourceLocator) async throws -> GalleryResourceDescriptor? {
        let entries = try await container.entries()
        guard let entry = entries.first(where: { location(for: $0.path) == locator }) else {
            return nil
        }
        return GalleryResourceDescriptor(
            locator: locator,
            byteCount: entry.uncompressedByteCount,
            modifiedAt: entry.modifiedAt,
            contentType: DirectoryGalleryStorageReader.contentType(for: locator.path.filename)
        )
    }

    public func read(_ locator: GalleryResourceLocator, range: GalleryResourceReadRange?) async throws -> Data {
        let entries = try await container.entries()
        guard let entry = entries.first(where: { location(for: $0.path) == locator }) else {
            throw AppError.file(.notFound)
        }
        let data = try await container.readEntry(at: entry.path)
        guard let range else { return data }
        guard range.offset < Int64(data.count) else { return Data() }
        let start = Int(range.offset)
        let end = min(data.count, start + range.length)
        return data.subdata(in: start..<end)
    }

    private func location(for rawPath: String) -> GalleryResourceLocator? {
        guard let archivePath = try? GalleryResourcePath(rawPath) else { return nil }
        let value = archivePath.value

        if let relative = stripping(layout.thumbnailsRoot, from: value),
           let path = try? GalleryResourcePath(relative) {
            return GalleryResourceLocator(namespace: .thumbnail, path: path)
        }
        if let relative = stripping(layout.metadataRoot, from: value),
           let path = try? GalleryResourcePath(relative) {
            return GalleryResourceLocator(namespace: .metadata, path: path)
        }
        if let relative = stripping(layout.originalsRoot, from: value),
           let path = try? GalleryResourcePath(relative) {
            return GalleryResourceLocator(namespace: .original, path: path)
        }

        let acceptsLegacyPath = layout.includesLegacyNestedFiles
            || (layout.includesLegacyRootFiles && !value.contains("/"))
        guard acceptsLegacyPath else { return nil }
        let pathExtension = URL(fileURLWithPath: value).pathExtension.lowercased()
        let namespace: GalleryResourceNamespace
        switch pathExtension {
        case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif":
            namespace = .original
        case "ehviewer", "json", "plist":
            namespace = .metadata
        default:
            return nil
        }
        return GalleryResourceLocator(namespace: namespace, path: archivePath)
    }

    private func stripping(_ root: String, from path: String) -> String? {
        guard !root.isEmpty else { return path }
        let prefix = root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }
}

/// ZIP/CBZ container with stored and DEFLATE entry support.
public actor ZIPArchiveContainer: ArchiveContainerReading {
    private struct Record: Sendable {
        var entry: ArchiveResourceEntry
        var compressionMethod: UInt16
        var flags: UInt16
        var crc32: UInt32
        var compressedSize: Int
        var localHeaderOffset: Int
    }

    private let archiveData: Data
    private let records: [Record]
    private let maximumEntryByteCount: Int64

    public init(
        url: URL,
        maximumArchiveByteCount: Int64 = 2 * 1_024 * 1_024 * 1_024,
        maximumEntryByteCount: Int64 = 512 * 1_024 * 1_024
    ) throws {
        guard maximumArchiveByteCount > 0, maximumEntryByteCount > 0 else {
            throw AppError.file(.invalidFormat)
        }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true,
                  Int64(values.fileSize ?? 0) <= maximumArchiveByteCount else {
                throw AppError.file(.invalidFormat)
            }
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            archiveData = data
            records = try Self.parseCentralDirectory(in: data)
            self.maximumEntryByteCount = maximumEntryByteCount
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.file(.invalidFormat)
        }
    }

    public func entries() -> [ArchiveResourceEntry] {
        records.map(\.entry)
    }

    public func readEntry(at path: String) throws -> Data {
        guard let record = records.first(where: { $0.entry.path == path }) else {
            throw AppError.file(.notFound)
        }
        guard record.flags & 0x1 == 0 else {
            throw AppError.file(.encryptedArchive)
        }
        guard record.entry.uncompressedByteCount <= maximumEntryByteCount else {
            throw AppError.file(.invalidFormat)
        }

        let offset = record.localHeaderOffset
        guard Self.uint32(archiveData, at: offset) == 0x0403_4B50,
              let nameLength = Self.uint16(archiveData, at: offset + 26),
              let extraLength = Self.uint16(archiveData, at: offset + 28) else {
            throw AppError.file(.invalidFormat)
        }
        let dataStart = offset + 30 + Int(nameLength) + Int(extraLength)
        let dataEnd = dataStart + record.compressedSize
        guard dataStart >= 0, dataEnd >= dataStart, dataEnd <= archiveData.count else {
            throw AppError.file(.invalidFormat)
        }
        let compressed = archiveData.subdata(in: dataStart..<dataEnd)

        let output: Data
        switch record.compressionMethod {
        case 0:
            output = compressed
        case 8:
            guard let outputSize = Int(exactly: record.entry.uncompressedByteCount) else {
                throw AppError.file(.invalidFormat)
            }
            output = try Self.inflateRaw(compressed, outputSize: outputSize)
        default:
            throw AppError.unsupported(.archiveFormat)
        }

        guard output.count == record.entry.uncompressedByteCount,
              Self.checksum(of: output) == record.crc32 else {
            throw AppError.file(.invalidFormat)
        }
        return output
    }

    private static func parseCentralDirectory(in data: Data) throws -> [Record] {
        guard data.count >= 22 else { throw AppError.file(.invalidFormat) }
        let earliest = max(0, data.count - 65_557)
        var endOffset: Int?
        for index in stride(from: data.count - 22, through: earliest, by: -1) {
            if uint32(data, at: index) == 0x0605_4B50,
               let commentLength = uint16(data, at: index + 20),
               index + 22 + Int(commentLength) == data.count {
                endOffset = index
                break
            }
        }
        guard let endOffset,
              uint16(data, at: endOffset + 4) == 0,
              uint16(data, at: endOffset + 6) == 0,
              let entriesOnDisk = uint16(data, at: endOffset + 8),
              let entryCount = uint16(data, at: endOffset + 10),
              let centralSize = uint32(data, at: endOffset + 12),
              let centralOffset = uint32(data, at: endOffset + 16),
              entriesOnDisk == entryCount,
              entryCount != UInt16.max,
              centralSize != UInt32.max,
              centralOffset != UInt32.max else {
            throw AppError.file(.invalidFormat)
        }

        var cursor = Int(centralOffset)
        let centralEnd = cursor + Int(centralSize)
        guard centralEnd <= data.count else { throw AppError.file(.invalidFormat) }
        var records: [Record] = []
        records.reserveCapacity(Int(entryCount))

        for _ in 0..<entryCount {
            guard cursor + 46 <= centralEnd,
                  uint32(data, at: cursor) == 0x0201_4B50,
                  let flags = uint16(data, at: cursor + 8),
                  let method = uint16(data, at: cursor + 10),
                  let crc = uint32(data, at: cursor + 16),
                  let compressedSize = uint32(data, at: cursor + 20),
                  let uncompressedSize = uint32(data, at: cursor + 24),
                  let nameLength = uint16(data, at: cursor + 28),
                  let extraLength = uint16(data, at: cursor + 30),
                  let commentLength = uint16(data, at: cursor + 32),
                  let localOffset = uint32(data, at: cursor + 42) else {
                throw AppError.file(.invalidFormat)
            }

            let nameStart = cursor + 46
            let nameEnd = nameStart + Int(nameLength)
            let next = nameEnd + Int(extraLength) + Int(commentLength)
            guard nameEnd <= centralEnd, next <= centralEnd else {
                throw AppError.file(.invalidFormat)
            }
            let nameData = data.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
            guard let name, !name.isEmpty else {
                throw AppError.file(.invalidFormat)
            }
            if !name.hasSuffix("/") {
                records.append(
                    Record(
                        entry: ArchiveResourceEntry(
                            path: name,
                            uncompressedByteCount: Int64(uncompressedSize)
                        ),
                        compressionMethod: method,
                        flags: flags,
                        crc32: crc,
                        compressedSize: Int(compressedSize),
                        localHeaderOffset: Int(localOffset)
                    )
                )
            }
            cursor = next
        }
        guard Set(records.map(\.entry.path)).count == records.count else {
            throw AppError.file(.invalidFormat)
        }
        return records
    }

    private static func inflateRaw(_ input: Data, outputSize: Int) throws -> Data {
        guard outputSize > 0 else { return Data() }
        var output = Data(count: outputSize)
        var stream = z_stream()
        let initialization = inflateInit2_(
            &stream,
            -MAX_WBITS,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initialization == Z_OK else { throw AppError.file(.invalidFormat) }
        defer { inflateEnd(&stream) }

        let status: Int32 = input.withUnsafeBytes { inputBuffer in
            output.withUnsafeMutableBytes { outputBuffer in
                stream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: inputBuffer.bindMemory(to: Bytef.self).baseAddress
                )
                stream.avail_in = uInt(inputBuffer.count)
                stream.next_out = outputBuffer.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(outputBuffer.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_out == outputSize else {
            throw AppError.file(.invalidFormat)
        }
        return output
    }

    private static func checksum(of data: Data) -> UInt32 {
        let value: uLong = data.withUnsafeBytes { buffer -> uLong in
            let initial = crc32(0, nil, 0)
            return crc32(
                initial,
                buffer.bindMemory(to: Bytef.self).baseAddress,
                uInt(buffer.count)
            )
        }
        return UInt32(truncatingIfNeeded: value)
    }

    private static func uint16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func uint32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
