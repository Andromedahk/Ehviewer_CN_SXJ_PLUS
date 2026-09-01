import Domain
import Foundation

/// A streaming ZIP writer optimized for image galleries. Images are already compressed, so
/// entries use the ZIP "stored" method and never load a whole page or gallery into memory.
enum StoredZIPArchiveWriter {
    struct Entry: Sendable {
        var sourceURL: URL
        var name: String
        var byteCount: Int64
        var modifiedAt: Date?
    }

    struct Progress: Sendable {
        var completedFiles: Int
        var completedBytes: Int64
        var currentFile: String?
    }

    private struct CentralRecord {
        var name: Data
        var crc32: UInt32
        var byteCount: UInt32
        var localHeaderOffset: UInt32
        var modificationTime: UInt16
        var modificationDate: UInt16
    }

    private static let copyBufferSize = 1_024 * 1_024
    private static let utf8AndDescriptorFlags: UInt16 = 0x0808

    static func write(
        entries: [Entry],
        to destinationURL: URL,
        progress: @escaping @Sendable (Progress) async throws -> Void
    ) async throws {
        let fileManager = FileManager.default
        guard !entries.isEmpty, entries.count < Int(UInt16.max) else {
            throw AppError.file(.invalidFormat)
        }
        if fileManager.fileExists(atPath: destinationURL.path) {
            do { try fileManager.removeItem(at: destinationURL) }
            catch { throw AppError.file(.notWritable) }
        }
        guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
            throw AppError.file(.notWritable)
        }

        let handle: FileHandle
        do { handle = try FileHandle(forWritingTo: destinationURL) }
        catch {
            try? fileManager.removeItem(at: destinationURL)
            throw AppError.file(.notWritable)
        }

        var offset: UInt64 = 0
        var completedBytes: Int64 = 0
        var records: [CentralRecord] = []
        records.reserveCapacity(entries.count)

        do {
            for (entryIndex, entry) in entries.enumerated() {
                try Task.checkCancellation()
                guard entry.byteCount >= 0,
                      entry.byteCount <= Int64(UInt32.max),
                      offset <= UInt64(UInt32.max),
                      let name = entry.name.data(using: .utf8),
                      !name.isEmpty,
                      name.count <= Int(UInt16.max),
                      !entry.name.contains("/"),
                      !entry.name.contains("\\") else {
                    throw AppError.unsupported(.archiveFormat)
                }
                let (dosTime, dosDate) = dosTimestamp(entry.modifiedAt)
                var localHeader = Data()
                localHeader.appendLittleEndian(UInt32(0x0403_4B50))
                localHeader.appendLittleEndian(UInt16(20))
                localHeader.appendLittleEndian(utf8AndDescriptorFlags)
                localHeader.appendLittleEndian(UInt16(0))
                localHeader.appendLittleEndian(dosTime)
                localHeader.appendLittleEndian(dosDate)
                localHeader.appendLittleEndian(UInt32(0))
                localHeader.appendLittleEndian(UInt32(0))
                localHeader.appendLittleEndian(UInt32(0))
                localHeader.appendLittleEndian(UInt16(name.count))
                localHeader.appendLittleEndian(UInt16(0))
                try write(localHeader, to: handle, offset: &offset)
                try write(name, to: handle, offset: &offset)

                try await progress(Progress(
                    completedFiles: entryIndex,
                    completedBytes: completedBytes,
                    currentFile: entry.name
                ))

                let input: FileHandle
                do { input = try FileHandle(forReadingFrom: entry.sourceURL) }
                catch { throw AppError.file(.notReadable) }
                var checksum = CRC32()
                var entryBytes: Int64 = 0
                do {
                    while true {
                        try Task.checkCancellation()
                        let chunk = try input.read(upToCount: copyBufferSize) ?? Data()
                        if chunk.isEmpty { break }
                        checksum.update(chunk)
                        entryBytes += Int64(chunk.count)
                        completedBytes += Int64(chunk.count)
                        try write(chunk, to: handle, offset: &offset)
                        try await progress(Progress(
                            completedFiles: entryIndex,
                            completedBytes: completedBytes,
                            currentFile: entry.name
                        ))
                    }
                    try input.close()
                } catch {
                    try? input.close()
                    throw error
                }
                guard entryBytes == entry.byteCount,
                      entryBytes <= Int64(UInt32.max) else {
                    throw AppError.file(.corrupt)
                }

                var descriptor = Data()
                descriptor.appendLittleEndian(UInt32(0x0807_4B50))
                descriptor.appendLittleEndian(checksum.value)
                descriptor.appendLittleEndian(UInt32(entryBytes))
                descriptor.appendLittleEndian(UInt32(entryBytes))
                try write(descriptor, to: handle, offset: &offset)
                records.append(CentralRecord(
                    name: name,
                    crc32: checksum.value,
                    byteCount: UInt32(entryBytes),
                    localHeaderOffset: UInt32(offset
                        - UInt64(descriptor.count)
                        - UInt64(entryBytes)
                        - UInt64(name.count)
                        - UInt64(localHeader.count)),
                    modificationTime: dosTime,
                    modificationDate: dosDate
                ))
                try await progress(Progress(
                    completedFiles: entryIndex + 1,
                    completedBytes: completedBytes,
                    currentFile: entry.name
                ))
            }

            try Task.checkCancellation()
            let centralOffset = offset
            for record in records {
                var header = Data()
                header.appendLittleEndian(UInt32(0x0201_4B50))
                header.appendLittleEndian(UInt16(0x0314))
                header.appendLittleEndian(UInt16(20))
                header.appendLittleEndian(utf8AndDescriptorFlags)
                header.appendLittleEndian(UInt16(0))
                header.appendLittleEndian(record.modificationTime)
                header.appendLittleEndian(record.modificationDate)
                header.appendLittleEndian(record.crc32)
                header.appendLittleEndian(record.byteCount)
                header.appendLittleEndian(record.byteCount)
                header.appendLittleEndian(UInt16(record.name.count))
                header.appendLittleEndian(UInt16(0))
                header.appendLittleEndian(UInt16(0))
                header.appendLittleEndian(UInt16(0))
                header.appendLittleEndian(UInt16(0))
                header.appendLittleEndian(UInt32(0))
                header.appendLittleEndian(record.localHeaderOffset)
                try write(header, to: handle, offset: &offset)
                try write(record.name, to: handle, offset: &offset)
            }
            let centralSize = offset - centralOffset
            guard offset <= UInt64(UInt32.max),
                  centralOffset <= UInt64(UInt32.max),
                  centralSize <= UInt64(UInt32.max) else {
                throw AppError.unsupported(.archiveFormat)
            }

            var end = Data()
            end.appendLittleEndian(UInt32(0x0605_4B50))
            end.appendLittleEndian(UInt16(0))
            end.appendLittleEndian(UInt16(0))
            end.appendLittleEndian(UInt16(records.count))
            end.appendLittleEndian(UInt16(records.count))
            end.appendLittleEndian(UInt32(centralSize))
            end.appendLittleEndian(UInt32(centralOffset))
            end.appendLittleEndian(UInt16(0))
            try write(end, to: handle, offset: &offset)
            try handle.synchronize()
            try handle.close()
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            try? handle.close()
            try? fileManager.removeItem(at: destinationURL)
            throw AppError.storageFull
        } catch {
            try? handle.close()
            try? fileManager.removeItem(at: destinationURL)
            if error is CancellationError { throw CancellationError() }
            throw error
        }
    }

    private static func write(_ data: Data, to handle: FileHandle, offset: inout UInt64) throws {
        do {
            try handle.write(contentsOf: data)
            offset += UInt64(data.count)
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    private static func dosTimestamp(_ date: Date?) -> (UInt16, UInt16) {
        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date ?? Date()
        )
        let year = min(2107, max(1980, components.year ?? 1980))
        let month = min(12, max(1, components.month ?? 1))
        let day = min(31, max(1, components.day ?? 1))
        let hour = min(23, max(0, components.hour ?? 0))
        let minute = min(59, max(0, components.minute ?? 0))
        let second = min(59, max(0, components.second ?? 0))
        return (
            UInt16((hour << 11) | (minute << 5) | (second / 2)),
            UInt16(((year - 1980) << 9) | (month << 5) | day)
        )
    }
}

private struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    private var checksum: UInt32 = 0xFFFF_FFFF

    mutating func update(_ data: Data) {
        for byte in data {
            let index = Int((checksum ^ UInt32(byte)) & 0xFF)
            checksum = Self.table[index] ^ (checksum >> 8)
        }
    }

    var value: UInt32 { checksum ^ 0xFFFF_FFFF }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}
