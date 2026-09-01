import Domain
import Foundation
import SWCompression

/// Pure-Swift 7z decoder. SWCompression expands a solid archive as one operation, so decoded
/// entries are staged in a temporary directory and subsequently read page-by-page from disk.
public actor SevenZipArchiveContainer: ArchiveContainerReading {
    private struct Record: Sendable {
        let entry: ArchiveResourceEntry
        let archiveIndex: Int
    }

    private var archiveData: Data
    private let records: [Record]
    private let extractionRoot: URL
    private let maximumEntryByteCount: Int64
    private let maximumTotalByteCount: Int64
    private var extractedFiles: [String: URL]?

    public init(
        url: URL,
        maximumArchiveByteCount: Int64 = 2 * 1_024 * 1_024 * 1_024,
        maximumEntryByteCount: Int64 = 512 * 1_024 * 1_024,
        maximumTotalByteCount: Int64 = 2 * 1_024 * 1_024 * 1_024
    ) throws {
        guard maximumArchiveByteCount > 0,
              maximumEntryByteCount > 0,
              maximumTotalByteCount > 0 else {
            throw AppError.file(.invalidFormat)
        }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true,
                  Int64(values.fileSize ?? 0) <= maximumArchiveByteCount else {
                throw AppError.file(.corrupt)
            }
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            let info = try SevenZipContainer.info(container: data)
            var total: Int64 = 0
            var parsed: [Record] = []
            for (index, value) in info.enumerated()
                where value.type == .regular && !value.isAnti {
                guard let size = value.size, size >= 0 else { throw AppError.file(.corrupt) }
                let byteCount = Int64(size)
                guard byteCount <= maximumEntryByteCount,
                      total <= maximumTotalByteCount - byteCount,
                      (try? GalleryResourcePath(value.name)) != nil else {
                    throw AppError.file(.corrupt)
                }
                total += byteCount
                parsed.append(Record(
                    entry: ArchiveResourceEntry(
                        path: value.name,
                        uncompressedByteCount: byteCount,
                        modifiedAt: value.modificationTime
                    ),
                    archiveIndex: index
                ))
            }
            guard Set(parsed.map(\.entry.path)).count == parsed.count else {
                throw AppError.file(.corrupt)
            }
            archiveData = data
            records = parsed
            extractionRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("EhViewer-7z-\(UUID().uuidString)", isDirectory: true)
            self.maximumEntryByteCount = maximumEntryByteCount
            self.maximumTotalByteCount = maximumTotalByteCount
        } catch let error as AppError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: extractionRoot)
    }

    public func entries() -> [ArchiveResourceEntry] {
        records.map(\.entry)
    }

    public func readEntry(at path: String) throws -> Data {
        guard records.contains(where: { $0.entry.path == path }) else {
            throw AppError.file(.notFound)
        }
        try extractIfNeeded()
        guard let fileURL = extractedFiles?[path] else { throw AppError.file(.corrupt) }
        do {
            return try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        } catch {
            throw AppError.file(.notReadable)
        }
    }

    private func extractIfNeeded() throws {
        guard extractedFiles == nil else { return }
        do {
            try FileManager.default.createDirectory(
                at: extractionRoot,
                withIntermediateDirectories: true
            )
            let decoded = try SevenZipContainer.open(container: archiveData)
            var total: Int64 = 0
            var files: [String: URL] = [:]
            for (outputIndex, record) in records.enumerated() {
                guard decoded.indices.contains(record.archiveIndex),
                      let data = decoded[record.archiveIndex].data,
                      Int64(data.count) == record.entry.uncompressedByteCount,
                      Int64(data.count) <= maximumEntryByteCount,
                      total <= maximumTotalByteCount - Int64(data.count) else {
                    throw AppError.file(.corrupt)
                }
                total += Int64(data.count)
                let fileURL = extractionRoot.appendingPathComponent(
                    String(format: "%08d.page", outputIndex),
                    isDirectory: false
                )
                try data.write(to: fileURL, options: [.atomic])
                files[record.entry.path] = fileURL
            }
            archiveData = Data()
            extractedFiles = files
        } catch let error as AppError {
            try? FileManager.default.removeItem(at: extractionRoot)
            throw error
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            try? FileManager.default.removeItem(at: extractionRoot)
            throw AppError.storageFull
        } catch {
            try? FileManager.default.removeItem(at: extractionRoot)
            throw Self.map(error)
        }
    }

    private static func map(_ error: any Error) -> AppError {
        if let sevenZipError = error as? SevenZipError,
           case .encryptionNotSupported = sevenZipError {
            return .file(.encryptedArchive)
        }
        return .file(.corrupt)
    }
}
