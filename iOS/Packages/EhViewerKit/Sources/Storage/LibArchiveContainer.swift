import Domain
import Foundation
import LibArchive

/// RAR/CBR adapter backed by the app-bundled libarchive XCFramework.
/// The third-party API stays private to Storage.
public actor LibArchiveContainer: ArchiveContainerReading {
    private let url: URL
    private let records: [ArchiveResourceEntry]
    private let maximumEntryByteCount: Int64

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
        self.url = url.standardizedFileURL
        do {
            let values = try self.url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true,
                  Int64(values.fileSize ?? 0) <= maximumArchiveByteCount else {
                throw AppError.file(.corrupt)
            }
            let entries = try ArchiveReader().entries(at: self.url)
            if entries.contains(where: { $0.isDataEncrypted || $0.isMetadataEncrypted }) {
                throw AppError.file(.encryptedArchive)
            }
            var total: Int64 = 0
            var parsed: [ArchiveResourceEntry] = []
            for entry in entries where entry.fileType == .regular {
                guard entry.size >= 0,
                      entry.size <= maximumEntryByteCount,
                      total <= maximumTotalByteCount - entry.size,
                      (try? GalleryResourcePath(entry.path)) != nil else {
                    throw AppError.file(.corrupt)
                }
                total += entry.size
                parsed.append(ArchiveResourceEntry(
                    path: entry.path,
                    uncompressedByteCount: entry.size,
                    modifiedAt: entry.modificationDate
                ))
            }
            guard Set(parsed.map(\.path)).count == parsed.count else {
                throw AppError.file(.corrupt)
            }
            records = parsed
            self.maximumEntryByteCount = maximumEntryByteCount
        } catch let error as AppError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    public func entries() -> [ArchiveResourceEntry] {
        records
    }

    public func readEntry(at path: String) throws -> Data {
        guard let record = records.first(where: { $0.path == path }) else {
            throw AppError.file(.notFound)
        }
        do {
            let data = try ArchiveReader().data(forEntryPath: path, in: url)
            guard Int64(data.count) <= maximumEntryByteCount,
                  Int64(data.count) == record.uncompressedByteCount else {
                throw AppError.file(.corrupt)
            }
            return data
        } catch let error as AppError {
            throw error
        } catch {
            throw Self.map(error)
        }
    }

    private static func map(_ error: any Error) -> AppError {
        let description = String(describing: error).lowercased()
        if description.contains("encrypt")
            || description.contains("passphrase")
            || description.contains("password") {
            return .file(.encryptedArchive)
        }
        if description.contains("permission") {
            return .permission(.fileAccess)
        }
        return .file(.corrupt)
    }
}
