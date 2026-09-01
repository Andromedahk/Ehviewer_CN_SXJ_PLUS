import Domain
import Foundation
@testable import Storage
import XCTest

final class LANMigrationTests: XCTestCase {
    func testEHBFFrameMatchesAndroidBigEndianLayoutAndStreamsAcrossReads() throws {
        let frame = LANMigrationFrame(
            messageType: 2,
            dataType: 1_005,
            pageIndex: 1,
            pageSize: 2,
            flags: 1,
            payload: Data([0xAA, 0xBB])
        )
        let encoded = try LANMigrationFrameCodec.encode(frame)
        XCTAssertEqual(
            encoded.map { String(format: "%02x", $0) }.joined(),
            "45484246010203ed0000000100000002000100000002aabb"
        )

        var decoder = LANMigrationFrameCodec()
        XCTAssertTrue(try decoder.append(encoded.prefix(7)).isEmpty)
        XCTAssertTrue(try decoder.append(encoded.dropFirst(7).prefix(10)).isEmpty)
        XCTAssertEqual(try decoder.append(encoded.dropFirst(17)), [frame])
    }

    func testAndroidDirectoryManifestAcknowledgementAndChunkRoundTrip() throws {
        let manifest = LANLegacyDirectoryManifest(
            gid: 123_456,
            directoryName: "123456-title",
            files: [LANLegacyFileMetadata(name: "originals/001.jpg", md5: "abc123", size: 42)],
            pageIndex: 3,
            pageSize: 5
        )
        XCTAssertEqual(
            try LANLegacyFrameCodec.decodeManifest(LANLegacyFrameCodec.encodeManifest(manifest)),
            manifest
        )

        let acknowledgement = LANLegacyDirectoryAcknowledgement(
            gid: manifest.gid,
            directoryName: manifest.directoryName,
            filesNeeded: ["originals/001.jpg"]
        )
        XCTAssertEqual(
            try LANLegacyFrameCodec.decodeAcknowledgement(
                LANLegacyFrameCodec.encodeAcknowledgement(acknowledgement)
            ),
            acknowledgement
        )

        let chunk = LANLegacyFileChunk(
            gid: manifest.gid,
            name: "originals/001.jpg",
            fileMD5: "abc123",
            chunkIndex: 0,
            chunkTotal: 1,
            data: Data([1, 2, 3]),
            isLast: true
        )
        XCTAssertEqual(
            try LANLegacyFrameCodec.decodeFileChunk(LANLegacyFrameCodec.encodeFileChunk(chunk)),
            chunk
        )
    }

    func testV2ChunkRejectsCorruptionAndInboxResumesFromDurableOffset() throws {
        let root = temporaryDirectory().appendingPathComponent("LAN")
        let payload = Data(repeating: 0x5A, count: LANMigrationProtocol.chunkSize + 17)
        let sessionID = UUID()
        let entry = LANMigrationManifestEntry(
            path: "downloads/42-gallery/originals/001.jpg",
            component: .downloads,
            size: Int64(payload.count),
            sha256: LANChecksum.sha256(payload)
        )
        var manifest = LANMigrationWireManifest(
            sessionID: sessionID,
            protocolVersion: 2,
            components: [.downloads],
            entries: [entry],
            manifestSHA256: ""
        )
        manifest.manifestSHA256 = try LANMigrationManifestValidator.digest(for: manifest)

        let firstData = payload.prefix(LANMigrationProtocol.chunkSize)
        let first = LANMigrationWireChunk(
            header: .init(
                sessionID: sessionID,
                path: entry.path,
                offset: 0,
                length: firstData.count,
                crc32: LANChecksum.crc32(firstData),
                isLast: false
            ),
            data: Data(firstData)
        )
        let inbox = LANMigrationInbox(rootURL: root)
        _ = try inbox.accept(manifest)
        _ = try inbox.append(first)

        let restored = LANMigrationInbox(rootURL: root)
        _ = try restored.accept(manifest)
        XCTAssertEqual(try restored.nextRequest()?.offset, Int64(firstData.count))

        let secondData = payload.dropFirst(firstData.count)
        let second = LANMigrationWireChunk(
            header: .init(
                sessionID: sessionID,
                path: entry.path,
                offset: Int64(firstData.count),
                length: secondData.count,
                crc32: LANChecksum.crc32(secondData),
                isLast: true
            ),
            data: Data(secondData)
        )
        _ = try restored.append(second)
        XCTAssertNil(try restored.nextRequest())
        let pending = try restored.finish()
        XCTAssertEqual(pending.manifest.manifestSHA256, manifest.manifestSHA256)

        var corruptPayload = try first.payload()
        corruptPayload[corruptPayload.count - 1] ^= 0xFF
        XCTAssertThrowsError(try LANMigrationWireChunk.decode(payload: corruptPayload)) { error in
            XCTAssertEqual(error as? LANMigrationProtocolError, .checksumMismatch)
        }
    }

    func testPendingSettingsAndDownloadsInstallBeforeLaunchAndKeepBackup() throws {
        let base = temporaryDirectory()
        let migrationRoot = base.appendingPathComponent("LANMigration")
        let downloadRoot = base.appendingPathComponent("Downloads")
        try FileManager.default.createDirectory(at: downloadRoot, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: downloadRoot.appendingPathComponent("old.txt"))

        let suiteName = "LANMigrationTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("Unable to create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("before", forKey: "reader.direction")
        let settingsURL = base.appendingPathComponent("settings.plist")
        let sourceDefaultsName = "LANMigrationSource.\(UUID().uuidString)"
        guard let sourceDefaults = UserDefaults(suiteName: sourceDefaultsName) else {
            return XCTFail("Unable to create source defaults")
        }
        defer { sourceDefaults.removePersistentDomain(forName: sourceDefaultsName) }
        sourceDefaults.set("after", forKey: "reader.direction")
        try UserDefaultsMigration.writeSnapshot(from: sourceDefaults, to: settingsURL)
        let imageData = Data("image".utf8)

        let sessionID = UUID()
        let entries = [
            LANMigrationManifestEntry(
                path: "settings/settings.plist",
                component: .settings,
                size: Int64(try Data(contentsOf: settingsURL).count),
                sha256: try LANChecksum.sha256(fileAt: settingsURL)
            ),
            LANMigrationManifestEntry(
                path: "downloads/42-gallery/originals/001.jpg",
                component: .downloads,
                size: Int64(imageData.count),
                sha256: LANChecksum.sha256(imageData)
            )
        ]
        var manifest = LANMigrationWireManifest(
            sessionID: sessionID,
            protocolVersion: 2,
            components: [.downloads, .settings],
            entries: entries,
            manifestSHA256: ""
        )
        manifest.manifestSHA256 = try LANMigrationManifestValidator.digest(for: manifest)
        let inbox = LANMigrationInbox(rootURL: migrationRoot)
        _ = try inbox.accept(manifest)
        for (entry, data) in [
            (entries[0], try Data(contentsOf: settingsURL)),
            (entries[1], imageData)
        ] {
            _ = try inbox.append(LANMigrationWireChunk(
                header: .init(
                    sessionID: sessionID,
                    path: entry.path,
                    offset: 0,
                    length: data.count,
                    crc32: LANChecksum.crc32(data),
                    isLast: true
                ),
                data: data
            ))
        }
        _ = try inbox.finish()

        XCTAssertTrue(try LANMigrationBootstrap.applyPendingImport(
            rootURL: migrationRoot,
            databaseURL: base.appendingPathComponent("eh.db"),
            downloadRoot: downloadRoot,
            defaults: defaults
        ))
        XCTAssertEqual(defaults.string(forKey: "reader.direction"), "after")
        XCTAssertEqual(
            try Data(contentsOf: downloadRoot
                .appendingPathComponent("42-gallery/originals/001.jpg")),
            imageData
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: migrationRoot
            .appendingPathComponent("Backups")
            .appendingPathComponent(sessionID.uuidString.lowercased())
            .appendingPathComponent("Downloads/old.txt").path))
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("EhViewer-LANMigration-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
