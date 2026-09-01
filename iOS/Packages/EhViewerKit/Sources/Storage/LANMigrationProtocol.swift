import CryptoKit
import Domain
import Foundation

enum LANMigrationProtocol {
    static let frameVersion: UInt8 = 1
    static let currentVersion = 2
    static let minimumVersion = 1
    static let serviceType = "_ehviewer-transfer._tcp"
    static let legacyPort: UInt16 = 54_321
    static let chunkSize = 256 * 1_024

    enum MessageType {
        static let error: UInt8 = 0
        static let received: UInt8 = 1
        static let send: UInt8 = 2
    }

    enum DataType {
        static let quickSearch: UInt16 = 1_001
        static let downloadInfo: UInt16 = 1_002
        static let downloadLabel: UInt16 = 1_003
        static let favoriteInfo: UInt16 = 1_004
        static let directoryManifest: UInt16 = 1_005
        static let directoryAcknowledgement: UInt16 = 1_006
        static let directoryFile: UInt16 = 1_007

        static let hello: UInt16 = 1_010
        static let helloAcknowledgement: UInt16 = 1_011
        static let migrationManifest: UInt16 = 1_012
        static let fileRequest: UInt16 = 1_013
        static let fileChunk: UInt16 = 1_014
        static let migrationComplete: UInt16 = 1_015
        static let protocolError: UInt16 = 1_016
    }

    enum Flag {
        static let lastChunk: UInt16 = 1
    }
}

struct LANMigrationFrame: Equatable, Sendable {
    static let magic = Data([0x45, 0x48, 0x42, 0x46]) // EHBF
    static let headerSize = 22

    var version: UInt8 = LANMigrationProtocol.frameVersion
    var messageType: UInt8
    var dataType: UInt16
    var pageIndex: Int32 = 0
    var pageSize: Int32 = 0
    var flags: UInt16 = 0
    var payload = Data()
}

enum LANMigrationProtocolError: Error, Equatable, Sendable {
    case invalidMagic
    case unsupportedFrameVersion(UInt8)
    case invalidPayloadLength(Int)
    case payloadTooLarge(Int)
    case truncatedPayload
    case invalidUTF8
    case stringTooLong
    case malformedPayload
    case checksumMismatch
    case invalidPath
    case unsupportedProtocolVersion
}

struct LANMigrationFrameCodec: Sendable {
    // Large libraries can produce multi-megabyte manifests; file chunks remain fixed at 256 KiB.
    static let maximumPayloadLength = 32 * 1_024 * 1_024

    private var buffer = Data()

    static func encode(_ frame: LANMigrationFrame) throws -> Data {
        guard frame.version == LANMigrationProtocol.frameVersion else {
            throw LANMigrationProtocolError.unsupportedFrameVersion(frame.version)
        }
        guard frame.payload.count <= maximumPayloadLength else {
            throw LANMigrationProtocolError.payloadTooLarge(frame.payload.count)
        }
        var data = Data(capacity: LANMigrationFrame.headerSize + frame.payload.count)
        data.append(LANMigrationFrame.magic)
        data.append(frame.version)
        data.append(frame.messageType)
        data.appendBigEndian(frame.dataType)
        data.appendBigEndian(UInt32(bitPattern: frame.pageIndex))
        data.appendBigEndian(UInt32(bitPattern: frame.pageSize))
        data.appendBigEndian(frame.flags)
        data.appendBigEndian(UInt32(frame.payload.count))
        data.append(frame.payload)
        return data
    }

    mutating func append(_ incoming: Data) throws -> [LANMigrationFrame] {
        buffer.append(incoming)
        var frames: [LANMigrationFrame] = []
        while buffer.count >= LANMigrationFrame.headerSize {
            guard buffer.prefix(4) == LANMigrationFrame.magic else {
                throw LANMigrationProtocolError.invalidMagic
            }
            let version = buffer[4]
            guard version == LANMigrationProtocol.frameVersion else {
                throw LANMigrationProtocolError.unsupportedFrameVersion(version)
            }
            let payloadLength = Int(buffer.readUInt32BE(at: 18))
            guard payloadLength <= Self.maximumPayloadLength else {
                throw LANMigrationProtocolError.payloadTooLarge(payloadLength)
            }
            let frameLength = LANMigrationFrame.headerSize + payloadLength
            guard buffer.count >= frameLength else { break }
            let payload = payloadLength == 0
                ? Data()
                : buffer.subdata(in: LANMigrationFrame.headerSize..<frameLength)
            frames.append(LANMigrationFrame(
                version: version,
                messageType: buffer[5],
                dataType: buffer.readUInt16BE(at: 6),
                pageIndex: Int32(bitPattern: buffer.readUInt32BE(at: 8)),
                pageSize: Int32(bitPattern: buffer.readUInt32BE(at: 12)),
                flags: buffer.readUInt16BE(at: 16),
                payload: payload
            ))
            buffer.removeFirst(frameLength)
        }
        return frames
    }
}

struct LANLegacyFileMetadata: Equatable, Sendable {
    var name: String
    var md5: String
    var size: Int64
}

struct LANLegacyDirectoryManifest: Equatable, Sendable {
    var gid: Int64
    var directoryName: String
    var files: [LANLegacyFileMetadata]
    var pageIndex: Int32
    var pageSize: Int32
}

struct LANLegacyDirectoryAcknowledgement: Equatable, Sendable {
    var gid: Int64
    var directoryName: String
    var filesNeeded: [String]
}

struct LANLegacyFileChunk: Equatable, Sendable {
    var gid: Int64
    var name: String
    var fileMD5: String
    var chunkIndex: Int32
    var chunkTotal: Int32
    var data: Data
    var isLast: Bool
}

enum LANLegacyFrameCodec {
    static func encodeDataHand(
        messageType: UInt8,
        dataType: UInt16,
        pageIndex: Int32,
        pageSize: Int32,
        data: Data
    ) throws -> LANMigrationFrame {
        let object: [String: Any] = [
            "messageType": Int(messageType),
            "dataType": Int(dataType),
            "data": try JSONSerialization.jsonObject(with: data),
            "totalSize": Int(pageSize),
            "part": Int(pageIndex)
        ]
        return LANMigrationFrame(
            messageType: messageType,
            dataType: dataType,
            pageIndex: pageIndex,
            pageSize: pageSize,
            payload: try JSONSerialization.data(withJSONObject: object)
        )
    }

    static func encodeManifest(_ manifest: LANLegacyDirectoryManifest) throws -> LANMigrationFrame {
        guard manifest.files.count <= Int(UInt16.max) else {
            throw LANMigrationProtocolError.malformedPayload
        }
        var payload = Data()
        payload.appendBigEndian(UInt64(bitPattern: manifest.gid))
        try payload.appendLegacyString(manifest.directoryName)
        payload.appendBigEndian(UInt16(manifest.files.count))
        for file in manifest.files {
            try payload.appendLegacyString(file.name)
            try payload.appendLegacyString(file.md5)
            payload.appendBigEndian(UInt64(bitPattern: file.size))
        }
        return LANMigrationFrame(
            messageType: LANMigrationProtocol.MessageType.send,
            dataType: LANMigrationProtocol.DataType.directoryManifest,
            pageIndex: manifest.pageIndex,
            pageSize: manifest.pageSize,
            payload: payload
        )
    }

    static func decodeManifest(_ frame: LANMigrationFrame) throws -> LANLegacyDirectoryManifest {
        var reader = LANBinaryReader(frame.payload)
        let gid = Int64(bitPattern: try reader.readUInt64())
        let directoryName = try reader.readLegacyString()
        let count = Int(try reader.readUInt16())
        var files: [LANLegacyFileMetadata] = []
        files.reserveCapacity(count)
        for _ in 0..<count {
            files.append(LANLegacyFileMetadata(
                name: try reader.readLegacyString(),
                md5: try reader.readLegacyString(),
                size: Int64(bitPattern: try reader.readUInt64())
            ))
        }
        try reader.requireEnd()
        return LANLegacyDirectoryManifest(
            gid: gid,
            directoryName: directoryName,
            files: files,
            pageIndex: frame.pageIndex,
            pageSize: frame.pageSize
        )
    }

    static func encodeAcknowledgement(
        _ acknowledgement: LANLegacyDirectoryAcknowledgement
    ) throws -> LANMigrationFrame {
        guard acknowledgement.filesNeeded.count <= Int(UInt16.max) else {
            throw LANMigrationProtocolError.malformedPayload
        }
        var payload = Data()
        payload.appendBigEndian(UInt64(bitPattern: acknowledgement.gid))
        try payload.appendLegacyString(acknowledgement.directoryName)
        payload.appendBigEndian(UInt16(acknowledgement.filesNeeded.count))
        for name in acknowledgement.filesNeeded {
            try payload.appendLegacyString(name)
        }
        return LANMigrationFrame(
            messageType: LANMigrationProtocol.MessageType.received,
            dataType: LANMigrationProtocol.DataType.directoryAcknowledgement,
            payload: payload
        )
    }

    static func decodeAcknowledgement(
        _ frame: LANMigrationFrame
    ) throws -> LANLegacyDirectoryAcknowledgement {
        var reader = LANBinaryReader(frame.payload)
        let gid = Int64(bitPattern: try reader.readUInt64())
        let directoryName = try reader.readLegacyString()
        let count = Int(try reader.readUInt16())
        var names: [String] = []
        names.reserveCapacity(count)
        for _ in 0..<count { names.append(try reader.readLegacyString()) }
        try reader.requireEnd()
        return LANLegacyDirectoryAcknowledgement(
            gid: gid,
            directoryName: directoryName,
            filesNeeded: names
        )
    }

    static func encodeFileChunk(_ chunk: LANLegacyFileChunk) throws -> LANMigrationFrame {
        guard chunk.data.count <= LANMigrationFrameCodec.maximumPayloadLength else {
            throw LANMigrationProtocolError.payloadTooLarge(chunk.data.count)
        }
        var payload = Data()
        payload.appendBigEndian(UInt64(bitPattern: chunk.gid))
        try payload.appendLegacyString(chunk.name)
        try payload.appendLegacyString(chunk.fileMD5)
        payload.appendBigEndian(UInt32(bitPattern: chunk.chunkIndex))
        payload.appendBigEndian(UInt32(bitPattern: chunk.chunkTotal))
        payload.appendBigEndian(UInt32(chunk.data.count))
        payload.append(chunk.data)
        return LANMigrationFrame(
            messageType: LANMigrationProtocol.MessageType.send,
            dataType: LANMigrationProtocol.DataType.directoryFile,
            pageIndex: chunk.chunkIndex,
            pageSize: chunk.chunkTotal,
            flags: chunk.isLast ? LANMigrationProtocol.Flag.lastChunk : 0,
            payload: payload
        )
    }

    static func decodeFileChunk(_ frame: LANMigrationFrame) throws -> LANLegacyFileChunk {
        var reader = LANBinaryReader(frame.payload)
        let gid = Int64(bitPattern: try reader.readUInt64())
        let name = try reader.readLegacyString()
        let md5 = try reader.readLegacyString()
        let chunkIndex = Int32(bitPattern: try reader.readUInt32())
        let chunkTotal = Int32(bitPattern: try reader.readUInt32())
        let length = Int(try reader.readUInt32())
        let data = try reader.readData(count: length)
        try reader.requireEnd()
        return LANLegacyFileChunk(
            gid: gid,
            name: name,
            fileMD5: md5,
            chunkIndex: chunkIndex,
            chunkTotal: chunkTotal,
            data: data,
            isLast: frame.flags & LANMigrationProtocol.Flag.lastChunk != 0
        )
    }
}

struct LANProtocolHello: Codable, Equatable, Sendable {
    var deviceName: String
    var sessionID: UUID?
    var supportedVersions: [Int]
    var capabilities: [String]
}

struct LANProtocolHelloAcknowledgement: Codable, Equatable, Sendable {
    var deviceName: String
    var sessionID: UUID
    var selectedVersion: Int
    var capabilities: [String]
}

struct LANMigrationManifestEntry: Codable, Equatable, Sendable {
    var path: String
    var component: LANMigrationComponent
    var size: Int64
    var sha256: String
}

struct LANMigrationWireManifest: Codable, Equatable, Sendable {
    var sessionID: UUID
    var protocolVersion: Int
    var components: [LANMigrationComponent]
    var entries: [LANMigrationManifestEntry]
    var manifestSHA256: String

    var totalBytes: Int64 { entries.reduce(0) { $0 + max(0, $1.size) } }
}

struct LANMigrationFileRequest: Codable, Equatable, Sendable {
    var sessionID: UUID
    var path: String
    var offset: Int64
}

struct LANMigrationCompletion: Codable, Equatable, Sendable {
    var sessionID: UUID
    var manifestSHA256: String
}

struct LANMigrationWireChunk: Equatable, Sendable {
    struct Header: Codable, Equatable, Sendable {
        var sessionID: UUID
        var path: String
        var offset: Int64
        var length: Int
        var crc32: UInt32
        var isLast: Bool
    }

    var header: Header
    var data: Data

    func payload() throws -> Data {
        let headerData = try LANMigrationJSON.encoder.encode(header)
        guard headerData.count <= Int(UInt16.max), header.length == data.count else {
            throw LANMigrationProtocolError.malformedPayload
        }
        var payload = Data()
        payload.appendBigEndian(UInt16(headerData.count))
        payload.append(headerData)
        payload.append(data)
        return payload
    }

    static func decode(payload: Data) throws -> Self {
        var reader = LANBinaryReader(payload)
        let headerLength = Int(try reader.readUInt16())
        let header = try LANMigrationJSON.decoder.decode(
            Header.self,
            from: reader.readData(count: headerLength)
        )
        let data = try reader.readData(count: header.length)
        try reader.requireEnd()
        guard LANChecksum.crc32(data) == header.crc32 else {
            throw LANMigrationProtocolError.checksumMismatch
        }
        return Self(header: header, data: data)
    }
}

enum LANMigrationJSON {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func frame<Value: Encodable>(
        _ value: Value,
        messageType: UInt8,
        dataType: UInt16
    ) throws -> LANMigrationFrame {
        LANMigrationFrame(
            messageType: messageType,
            dataType: dataType,
            payload: try encoder.encode(value)
        )
    }
}

enum LANChecksum {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while true {
            let data = try handle.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty { break }
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func md5(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = Insecure.MD5()
        while true {
            let data = try handle.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty { break }
            digest.update(data: data)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1)))
            }
        }
        return ~crc
    }
}

private struct LANBinaryReader {
    private let data: Data
    private var offset = 0

    init(_ data: Data) { self.data = data }

    mutating func readUInt16() throws -> UInt16 {
        let bytes = try readData(count: 2)
        return bytes.readUInt16BE(at: 0)
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = try readData(count: 4)
        return bytes.readUInt32BE(at: 0)
    }

    mutating func readUInt64() throws -> UInt64 {
        let bytes = try readData(count: 8)
        return bytes.readUInt64BE(at: 0)
    }

    mutating func readLegacyString() throws -> String {
        let length = Int(try readUInt16())
        let value = try readData(count: length)
        guard let string = String(data: value, encoding: .utf8) else {
            throw LANMigrationProtocolError.invalidUTF8
        }
        return string
    }

    mutating func readData(count: Int) throws -> Data {
        guard count >= 0, offset <= data.count, count <= data.count - offset else {
            throw LANMigrationProtocolError.truncatedPayload
        }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    func requireEnd() throws {
        guard offset == data.count else { throw LANMigrationProtocolError.malformedPayload }
    }
}

private extension Data {
    mutating func appendLegacyString(_ value: String) throws {
        let bytes = Data(value.utf8)
        guard bytes.count <= Int(UInt16.max) else {
            throw LANMigrationProtocolError.stringTooLong
        }
        appendBigEndian(UInt16(bytes.count))
        append(bytes)
    }

    mutating func appendBigEndian(_ value: UInt16) {
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func appendBigEndian(_ value: UInt64) {
        append(UInt8((value >> 56) & 0xFF))
        append(UInt8((value >> 48) & 0xFF))
        append(UInt8((value >> 40) & 0xFF))
        append(UInt8((value >> 32) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    func readUInt16BE(at index: Int) -> UInt16 {
        UInt16(self[index]) << 8 | UInt16(self[index + 1])
    }

    func readUInt32BE(at index: Int) -> UInt32 {
        UInt32(self[index]) << 24
            | UInt32(self[index + 1]) << 16
            | UInt32(self[index + 2]) << 8
            | UInt32(self[index + 3])
    }

    func readUInt64BE(at index: Int) -> UInt64 {
        UInt64(self[index]) << 56
            | UInt64(self[index + 1]) << 48
            | UInt64(self[index + 2]) << 40
            | UInt64(self[index + 3]) << 32
            | UInt64(self[index + 4]) << 24
            | UInt64(self[index + 5]) << 16
            | UInt64(self[index + 6]) << 8
            | UInt64(self[index + 7])
    }
}
