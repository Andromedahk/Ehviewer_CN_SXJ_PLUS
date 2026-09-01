import Domain
import Foundation
import XCTest
@testable import Storage

final class SMBStorageBackendTests: XCTestCase {
    func testProfileTestPersistsOnlyNonSecretConfigurationAndSelectsBackend() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = SMBStorageProfile(
            id: "nas-home",
            name: "Home NAS",
            host: "nas.local",
            share: "Comics",
            basePath: "EhViewer",
            username: "reader",
            requiresEncryption: true,
            timeoutSeconds: 45
        )

        let saved = try await fixture.service.saveAndTestSMBProfile(profile, password: "secret")
        try await fixture.service.selectSMBDownloadStorage(profileID: saved.id)

        let profiles = await fixture.service.smbProfiles()
        let selection = await fixture.service.selectedDownloadStorage()
        let storedPassword = await fixture.secure.string(
            for: .smbPassword(profileID: "nas-home")
        )
        XCTAssertEqual(profiles, [saved])
        XCTAssertEqual(selection, .smb(profileID: "nas-home"))
        XCTAssertEqual(storedPassword, "secret")
        let serializedProfiles = await fixture.settings.string(
            forKey: "storage.smb.profiles.v1",
            defaultValue: nil
        )
        XCTAssertFalse(try XCTUnwrap(serializedProfiles).contains("secret"))
        let profileTestSessionCount = await fixture.factory.makeCount()
        let filesAfterTest = await fixture.server.files()
        let directoriesAfterTest = await fixture.server.directories()
        XCTAssertEqual(profileTestSessionCount, 1)
        XCTAssertTrue(filesAfterTest.isEmpty)
        XCTAssertFalse(directoriesAfterTest.contains {
            $0.contains(".ehviewer-test-")
        })
    }

    func testCommitUploadsThroughOnePooledSessionAndAtomicallyPromotesGallery() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = SMBStorageProfile(
            id: "nas",
            name: "NAS",
            host: "nas.local",
            share: "Comics",
            basePath: "EhViewer",
            username: "reader"
        )
        _ = try await fixture.service.saveAndTestSMBProfile(profile, password: "secret")
        try await fixture.service.selectSMBDownloadStorage(profileID: profile.id)

        let originals = fixture.root.appendingPathComponent("local/originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let first = Data("page-one".utf8)
        let second = Data("page-two".utf8)
        try first.write(to: originals.appendingPathComponent("00000001.jpg"))
        try second.write(to: originals.appendingPathComponent("00000002.png"))
        await fixture.server.seedDirectory("EhViewer/42/originals")
        await fixture.server.seedFile("EhViewer/42/originals/obsolete.jpg", data: Data("old".utf8))

        try await fixture.service.commitDownload(SMBDownloadCommitRequest(
            galleryID: 42,
            directoryName: "42",
            profileID: profile.id,
            localOriginalsDirectory: originals
        ))

        let remoteFiles = await fixture.server.files()
        XCTAssertEqual(remoteFiles["EhViewer/42/originals/00000001.jpg"], first)
        XCTAssertEqual(remoteFiles["EhViewer/42/originals/00000002.png"], second)
        XCTAssertNil(remoteFiles["EhViewer/42/originals/obsolete.jpg"])
        XCTAssertFalse(remoteFiles.keys.contains { $0.contains(".ehviewer-staging") })
        XCTAssertFalse(remoteFiles.keys.contains { $0.contains(".ehviewer-backup") })
        let sessionCount = await fixture.factory.makeCount()
        XCTAssertEqual(sessionCount, 2) // isolated test + pooled commit

        let moves = await fixture.server.moves()
        XCTAssertTrue(moves.contains { $0.0 == "EhViewer/42" && $0.1.contains(".ehviewer-backup") })
        XCTAssertTrue(moves.contains { $0.0.contains(".ehviewer-staging") && $0.1 == "EhViewer/42" })
        let journalFiles = try FileManager.default.contentsOfDirectory(
            at: fixture.journalRoot,
            includingPropertiesForKeys: nil
        )
        XCTAssertTrue(journalFiles.isEmpty)

        let loaded = try await fixture.service.page(
            galleryID: 42,
            directoryName: "42",
            profileID: profile.id,
            index: 0
        )
        XCTAssertEqual(loaded?.data, first)
        XCTAssertEqual(loaded?.origin, .smb)
    }

    func testFailedProbePreservesExistingProfileAndCredential() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = SMBStorageProfile(
            id: "stable-nas",
            name: "Working NAS",
            host: "nas.local",
            share: "Comics",
            basePath: "EhViewer",
            username: "reader"
        )
        let saved = try await fixture.service.saveAndTestSMBProfile(profile, password: "working")
        await fixture.server.failNextWrite(with: .network(.offline))
        var edited = profile
        edited.name = "Unreachable NAS"

        do {
            _ = try await fixture.service.saveAndTestSMBProfile(edited, password: "replacement")
            XCTFail("Expected the isolated connection probe to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .network(.offline))
        }

        let profiles = await fixture.service.smbProfiles()
        let password = await fixture.secure.string(for: .smbPassword(profileID: profile.id))
        let remoteDirectories = await fixture.server.directories()
        XCTAssertEqual(profiles, [saved])
        XCTAssertEqual(password, "working")
        XCTAssertFalse(remoteDirectories.contains { $0.contains(".ehviewer-test-") })
    }

    func testReadThroughCacheAvoidsSecondRemoteBodyRead() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let upstream = CountingSMBTransport(files: ["originals/1.jpg": Data("cached".utf8)])
        let cache = try SMBCachedResourceTransport(
            upstream: upstream,
            rootURL: root,
            maximumByteCount: 1_024 * 1_024,
            validationInterval: 3_600
        )

        let first = try await cache.readFile(at: "originals/1.jpg", range: nil)
        let second = try await cache.readFile(at: "originals/1.jpg", range: nil)
        let range = try GalleryResourceReadRange(offset: 1, length: 3)
        let partial = try await cache.readFile(at: "originals/1.jpg", range: range)

        XCTAssertEqual(first, Data("cached".utf8))
        XCTAssertEqual(second, first)
        XCTAssertEqual(partial, Data("ach".utf8))
        let bodyReadCount = await upstream.bodyReadCount()
        XCTAssertEqual(bodyReadCount, 1)
    }

    func testStorageMigrationMovesBothDirectionsAndRepeatedRunIsIdempotent() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = try await saveMigrationProfile(fixture: fixture)
        let downloadsRoot = fixture.root.appendingPathComponent("Downloads", isDirectory: true)
        let originals = downloadsRoot.appendingPathComponent("100/originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let page = Data("migration-page".utf8)
        try page.write(to: originals.appendingPathComponent("00000001.jpg"))
        let repository = MigrationRepository(
            downloads: [finishedDownload(gid: 100, pages: 1)],
            bindings: [DownloadDirectoryBinding(gid: 100, directoryName: "100")]
        )
        let synchronizer = MigrationSynchronizer(repository: repository)
        let migration = StorageMigrationCoordinator(
            repository: repository,
            synchronizer: synchronizer,
            smbStorage: fixture.service,
            localDownloadRoot: downloadsRoot,
            stateRoot: fixture.root.appendingPathComponent("MigrationState")
        )

        let toSMB = StorageMigrationRequest(direction: .localToSMB, smbProfileID: profile.id)
        try await migration.start(toSMB)
        try await eventually { await migration.snapshot()?.state == .completed }
        let uploadedFiles = await fixture.server.files()
        XCTAssertEqual(uploadedFiles["EhViewer/100/originals/00000001.jpg"], page)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: originals.appendingPathComponent("00000001.jpg").path
        ))
        let remoteBinding = await repository.binding(gid: 100)
        XCTAssertEqual(remoteBinding?.storageType, DownloadDirectoryBinding.smbStorageType)
        XCTAssertEqual(remoteBinding?.storageProfileID, profile.id)

        try await migration.start(toSMB)
        let repeatedUpload = await migration.snapshot()
        XCTAssertEqual(repeatedUpload?.state, .completed)
        XCTAssertTrue(repeatedUpload?.galleries.isEmpty == true)

        let toLocal = StorageMigrationRequest(direction: .smbToLocal, smbProfileID: profile.id)
        try await migration.start(toLocal)
        try await eventually { await migration.snapshot()?.state == .completed }
        XCTAssertEqual(
            try Data(contentsOf: originals.appendingPathComponent("00000001.jpg")),
            page
        )
        let filesAfterDownload = await fixture.server.files()
        XCTAssertNil(filesAfterDownload["EhViewer/100/originals/00000001.jpg"])
        let localBinding = await repository.binding(gid: 100)
        XCTAssertEqual(localBinding?.storageType, DownloadDirectoryBinding.localStorageType)
        XCTAssertNil(localBinding?.storageProfileID)

        try await migration.start(toLocal)
        let repeatedDownload = await migration.snapshot()
        XCTAssertEqual(repeatedDownload?.state, .completed)
        XCTAssertTrue(repeatedDownload?.galleries.isEmpty == true)
    }

    func testStorageMigrationCanSkipFailedGalleryAndContinue() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = try await saveMigrationProfile(fixture: fixture)
        let downloadsRoot = fixture.root.appendingPathComponent("Downloads", isDirectory: true)
        let validOriginals = downloadsRoot.appendingPathComponent("202/originals", isDirectory: true)
        try FileManager.default.createDirectory(
            at: validOriginals,
            withIntermediateDirectories: true
        )
        try Data("valid".utf8).write(
            to: validOriginals.appendingPathComponent("00000001.jpg")
        )
        let repository = MigrationRepository(
            downloads: [finishedDownload(gid: 201, pages: 1), finishedDownload(gid: 202, pages: 1)],
            bindings: [
                DownloadDirectoryBinding(gid: 201, directoryName: "201"),
                DownloadDirectoryBinding(gid: 202, directoryName: "202")
            ]
        )
        let migration = StorageMigrationCoordinator(
            repository: repository,
            synchronizer: MigrationSynchronizer(repository: repository),
            smbStorage: fixture.service,
            localDownloadRoot: downloadsRoot,
            stateRoot: fixture.root.appendingPathComponent("MigrationState")
        )

        try await migration.start(StorageMigrationRequest(
            direction: .localToSMB,
            smbProfileID: profile.id,
            automaticallySkipsInvalidGalleries: false
        ))
        try await eventually {
            let snapshot = await migration.snapshot()
            return snapshot?.state == .failed && snapshot?.failedGalleryID == 201
        }
        try await migration.skipFailedGallery()
        try await eventually { await migration.snapshot()?.state == .completed }

        let finalSnapshot = await migration.snapshot()
        let snapshot = try XCTUnwrap(finalSnapshot)
        XCTAssertEqual(snapshot.skippedGalleryCount, 1)
        XCTAssertEqual(snapshot.completedGalleryCount, 1)
        XCTAssertEqual(snapshot.galleries.first(where: { $0.gid == 201 })?.state, .skipped)
        XCTAssertEqual(snapshot.galleries.first(where: { $0.gid == 202 })?.state, .completed)
        let remoteFiles = await fixture.server.files()
        XCTAssertEqual(remoteFiles["EhViewer/202/originals/00000001.jpg"], Data("valid".utf8))
    }

    func testStorageMigrationAutomaticallySkipsInvalidGalleryAndContinues() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = try await saveMigrationProfile(fixture: fixture)
        let downloadsRoot = fixture.root.appendingPathComponent("Downloads", isDirectory: true)
        let validOriginals = downloadsRoot.appendingPathComponent("212/originals", isDirectory: true)
        try FileManager.default.createDirectory(
            at: validOriginals,
            withIntermediateDirectories: true
        )
        try Data("next".utf8).write(
            to: validOriginals.appendingPathComponent("00000001.jpg")
        )
        let repository = MigrationRepository(
            downloads: [finishedDownload(gid: 211, pages: 1), finishedDownload(gid: 212, pages: 1)],
            bindings: [
                DownloadDirectoryBinding(gid: 211, directoryName: "211"),
                DownloadDirectoryBinding(gid: 212, directoryName: "212")
            ]
        )
        let migration = StorageMigrationCoordinator(
            repository: repository,
            synchronizer: MigrationSynchronizer(repository: repository),
            smbStorage: fixture.service,
            localDownloadRoot: downloadsRoot,
            stateRoot: fixture.root.appendingPathComponent("MigrationState")
        )

        try await migration.start(StorageMigrationRequest(
            direction: .localToSMB,
            smbProfileID: profile.id
        ))
        try await eventually { await migration.snapshot()?.state == .completed }

        let completedSnapshot = await migration.snapshot()
        let finalSnapshot = try XCTUnwrap(completedSnapshot)
        XCTAssertEqual(finalSnapshot.skippedGalleryCount, 1)
        XCTAssertEqual(finalSnapshot.completedGalleryCount, 1)
        XCTAssertEqual(finalSnapshot.galleries.first(where: { $0.gid == 211 })?.state, .skipped)
        XCTAssertEqual(finalSnapshot.galleries.first(where: { $0.gid == 212 })?.state, .completed)
        let remoteFiles = await fixture.server.files()
        XCTAssertEqual(remoteFiles["EhViewer/212/originals/00000001.jpg"], Data("next".utf8))
    }

    func testStorageMigrationRestoresPartialFileAndResumesAfterRestart() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = try await saveMigrationProfile(fixture: fixture)
        let downloadsRoot = fixture.root.appendingPathComponent("Downloads", isDirectory: true)
        let source = fixture.root.appendingPathComponent("Seed/originals", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let page = Data(repeating: 0x5A, count: 3 * 1_024 * 1_024)
        try page.write(to: source.appendingPathComponent("00000001.jpg"))
        try await fixture.service.commitDownload(SMBDownloadCommitRequest(
            galleryID: 303,
            directoryName: "303",
            profileID: profile.id,
            localOriginalsDirectory: source
        ))
        await fixture.server.setReadDelay(milliseconds: 60)
        let repository = MigrationRepository(
            downloads: [finishedDownload(gid: 303, pages: 1)],
            bindings: [DownloadDirectoryBinding(
                gid: 303,
                directoryName: "303",
                storageType: DownloadDirectoryBinding.smbStorageType,
                storageProfileID: profile.id
            )]
        )
        let stateRoot = fixture.root.appendingPathComponent("MigrationState")
        let first = StorageMigrationCoordinator(
            repository: repository,
            synchronizer: MigrationSynchronizer(repository: repository),
            smbStorage: fixture.service,
            localDownloadRoot: downloadsRoot,
            stateRoot: stateRoot
        )
        try await first.start(StorageMigrationRequest(
            direction: .smbToLocal,
            smbProfileID: profile.id
        ))
        try await eventually(timeout: 5, description: "observe partial migration progress") {
            guard let snapshot = await first.snapshot(),
                  let gallery = snapshot.galleries.first else { return false }
            return gallery.copiedBytes > 0 && gallery.copiedBytes < gallery.totalBytes
        }
        await first.pause()
        try await eventually { await first.snapshot()?.state == .paused }
        let savedBytes = await first.snapshot()?.galleries.first?.copiedBytes ?? 0
        XCTAssertGreaterThan(savedBytes, 0)

        let restored = StorageMigrationCoordinator(
            repository: repository,
            synchronizer: MigrationSynchronizer(repository: repository),
            smbStorage: fixture.service,
            localDownloadRoot: downloadsRoot,
            stateRoot: stateRoot
        )
        await restored.restoreAfterLaunch()
        let restoredPausedSnapshot = await restored.snapshot()
        XCTAssertEqual(restoredPausedSnapshot?.state, .paused)
        XCTAssertEqual(restoredPausedSnapshot?.galleries.first?.copiedBytes, savedBytes)
        try await restored.resume()
        try await eventually(timeout: 5, description: "complete restored migration") {
            await restored.snapshot()?.state == .completed
        }
        XCTAssertEqual(
            try Data(contentsOf: downloadsRoot.appendingPathComponent("303/originals/00000001.jpg")),
            page
        )
    }

    func testCancellingStorageMigrationPersistsStateAndRemovesPartialFile() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let profile = try await saveMigrationProfile(fixture: fixture)
        let downloadsRoot = fixture.root.appendingPathComponent("Downloads", isDirectory: true)
        let source = fixture.root.appendingPathComponent("Seed/originals", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(repeating: 0x44, count: 4 * 1_024 * 1_024).write(
            to: source.appendingPathComponent("00000001.jpg")
        )
        try await fixture.service.commitDownload(SMBDownloadCommitRequest(
            galleryID: 404,
            directoryName: "404",
            profileID: profile.id,
            localOriginalsDirectory: source
        ))
        await fixture.server.setReadDelay(milliseconds: 80)
        let repository = MigrationRepository(
            downloads: [finishedDownload(gid: 404, pages: 1)],
            bindings: [DownloadDirectoryBinding(
                gid: 404,
                directoryName: "404",
                storageType: DownloadDirectoryBinding.smbStorageType,
                storageProfileID: profile.id
            )]
        )
        let stateRoot = fixture.root.appendingPathComponent("MigrationState")
        let migration = StorageMigrationCoordinator(
            repository: repository,
            synchronizer: MigrationSynchronizer(repository: repository),
            smbStorage: fixture.service,
            localDownloadRoot: downloadsRoot,
            stateRoot: stateRoot
        )
        try await migration.start(StorageMigrationRequest(
            direction: .smbToLocal,
            smbProfileID: profile.id
        ))
        try await eventually(timeout: 5) {
            await migration.snapshot()?.galleries.first?.copiedBytes ?? 0 > 0
        }
        await migration.cancel()
        let cancelledSnapshot = await migration.snapshot()
        XCTAssertEqual(cancelledSnapshot?.state, .cancelled)
        let originals = downloadsRoot.appendingPathComponent("404/originals")
        let children = try FileManager.default.contentsOfDirectory(
            at: originals,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(children.contains { $0.lastPathComponent.hasSuffix(".ehmigrate.part") })
        let restored = StorageMigrationCoordinator(
            repository: repository,
            synchronizer: MigrationSynchronizer(repository: repository),
            smbStorage: fixture.service,
            localDownloadRoot: downloadsRoot,
            stateRoot: stateRoot
        )
        await restored.restoreAfterLaunch()
        let restoredCancelledSnapshot = await restored.snapshot()
        XCTAssertEqual(restoredCancelledSnapshot?.state, .cancelled)
    }

    private struct Fixture {
        var root: URL
        var journalRoot: URL
        var settings: SMBMemorySettings
        var secure: SMBMemorySecureStore
        var server: FakeSMBServer
        var factory: FakeSMBSessionFactory
        var service: SMBStorageService
    }

    private func makeFixture() throws -> Fixture {
        let root = try makeTemporaryDirectory()
        let settings = SMBMemorySettings()
        let secure = SMBMemorySecureStore()
        let server = FakeSMBServer()
        let factory = FakeSMBSessionFactory(server: server)
        let cacheRoot = root.appendingPathComponent("cache", isDirectory: true)
        let journalRoot = root.appendingPathComponent("journals", isDirectory: true)
        let service = SMBStorageService(
            settings: settings,
            secureStorage: secure,
            sessionFactory: factory,
            cacheRoot: cacheRoot,
            journalRoot: journalRoot
        )
        return Fixture(
            root: root,
            journalRoot: journalRoot,
            settings: settings,
            secure: secure,
            server: server,
            factory: factory,
            service: service
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SMBStorageBackendTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func saveMigrationProfile(fixture: Fixture) async throws -> SMBStorageProfile {
        let profile = SMBStorageProfile(
            id: "migration-nas",
            name: "Migration NAS",
            host: "nas.local",
            share: "Comics",
            basePath: "EhViewer",
            username: "reader"
        )
        return try await fixture.service.saveAndTestSMBProfile(profile, password: "secret")
    }

    private func finishedDownload(gid: Int64, pages: Int) -> DownloadInfo {
        var gallery = Gallery(gid: gid)
        gallery.pages = pages
        return DownloadInfo(gallery: gallery, state: .finished)
    }

    private func eventually(
        timeout: TimeInterval = 3,
        description: String = "condition",
        condition: () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(
            domain: "SMBStorageBackendTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Timed out waiting to \(description)"]
        )
    }
}

private actor SMBMemorySettings: SettingsStore {
    private var values: [String: Any] = [:]

    func bool(forKey key: String, defaultValue: Bool) -> Bool { values[key] as? Bool ?? defaultValue }
    func integer(forKey key: String, defaultValue: Int) -> Int { values[key] as? Int ?? defaultValue }
    func double(forKey key: String, defaultValue: Double) -> Double { values[key] as? Double ?? defaultValue }
    func string(forKey key: String, defaultValue: String?) -> String? { values[key] as? String ?? defaultValue }
    func set(_ value: Bool, forKey key: String) { values[key] = value }
    func set(_ value: Int, forKey key: String) { values[key] = value }
    func set(_ value: Double, forKey key: String) { values[key] = value }
    func set(_ value: String?, forKey key: String) { values[key] = value }
    func removeValue(forKey key: String) { values.removeValue(forKey: key) }
    func containsValue(forKey key: String) -> Bool { values[key] != nil }
}

private actor SMBMemorySecureStore: SecureStore {
    private var values: [SecureStorageKey: String] = [:]

    func string(for key: SecureStorageKey) -> String? { values[key] }
    func set(_ value: String, for key: SecureStorageKey) { values[key] = value }
    func removeValue(for key: SecureStorageKey) { values.removeValue(forKey: key) }
    func containsValue(for key: SecureStorageKey) -> Bool { values[key] != nil }
}

private actor FakeSMBSessionFactory: SMBClientSessionFactory {
    private let server: FakeSMBServer
    private var count = 0

    init(server: FakeSMBServer) {
        self.server = server
    }

    func makeSession(profile _: SMBStorageProfile, password _: String) -> any SMBClientSession {
        count += 1
        return FakeSMBSession(server: server)
    }

    func makeCount() -> Int { count }
}

private actor FakeSMBSession: SMBClientSession {
    private let server: FakeSMBServer

    init(server: FakeSMBServer) { self.server = server }

    func echo() {}
    func disconnect() {}
    func list(path: String, recursive: Bool) async throws -> [SMBResourceEntry] {
        try await server.list(path: path, recursive: recursive)
    }
    func descriptor(path: String) async -> SMBResourceEntry? { await server.descriptor(path: path) }
    func itemKind(path: String) async -> SMBItemKind? { await server.itemKind(path: path) }
    func read(path: String, range: GalleryResourceReadRange?) async throws -> Data {
        try await server.read(path: path, range: range)
    }
    func createDirectory(path: String) async throws { try await server.createDirectory(path) }
    func removeItem(path: String) async throws { try await server.removeItem(path) }
    func moveItem(from sourcePath: String, to destinationPath: String) async throws {
        try await server.move(from: sourcePath, to: destinationPath)
    }
    func write(_ data: Data, path: String) async throws { try await server.write(data, path: path) }
    func upload(localURL: URL, path: String) async throws {
        try await server.write(Data(contentsOf: localURL), path: path)
    }
}

private actor FakeSMBServer {
    private var storedFiles: [String: Data] = [:]
    private var storedDirectories: Set<String> = [""]
    private var moveLog: [(String, String)] = []
    private var nextWriteError: AppError?
    private var readDelay: Duration?

    func seedDirectory(_ path: String) {
        var current = ""
        for component in normalized(path).split(separator: "/") {
            current = current.isEmpty ? String(component) : "\(current)/\(component)"
            storedDirectories.insert(current)
        }
    }

    func seedFile(_ path: String, data: Data) {
        let path = normalized(path)
        seedDirectory(parent(path))
        storedFiles[path] = data
    }

    func files() -> [String: Data] { storedFiles }
    func directories() -> Set<String> { storedDirectories }
    func moves() -> [(String, String)] { moveLog }
    func failNextWrite(with error: AppError) { nextWriteError = error }
    func setReadDelay(milliseconds: Int) {
        readDelay = .milliseconds(max(0, milliseconds))
    }

    func itemKind(path: String) -> SMBItemKind? {
        let path = normalized(path)
        if storedDirectories.contains(path) { return .directory }
        if storedFiles[path] != nil { return .file }
        return nil
    }

    func list(path: String, recursive: Bool) throws -> [SMBResourceEntry] {
        let root = normalized(path)
        guard storedDirectories.contains(root) else { throw AppError.file(.notFound) }
        let prefix = root.isEmpty ? "" : root + "/"
        return storedFiles.compactMap { path, data in
            guard path.hasPrefix(prefix) else { return nil }
            let relative = String(path.dropFirst(prefix.count))
            guard recursive || !relative.contains("/") else { return nil }
            return SMBResourceEntry(relativePath: relative, byteCount: Int64(data.count))
        }
    }

    func descriptor(path: String) -> SMBResourceEntry? {
        let path = normalized(path)
        return storedFiles[path].map {
            SMBResourceEntry(relativePath: path, byteCount: Int64($0.count))
        }
    }

    func read(path: String, range: GalleryResourceReadRange?) async throws -> Data {
        if let readDelay { try await Task.sleep(for: readDelay) }
        guard let data = storedFiles[normalized(path)] else { throw AppError.file(.notFound) }
        guard let range else { return data }
        guard range.offset < data.count else { return Data() }
        let start = Int(range.offset)
        return data.subdata(in: start..<min(data.count, start + range.length))
    }

    func createDirectory(_ path: String) throws {
        let path = normalized(path)
        guard storedFiles[path] == nil else { throw AppError.file(.conflict) }
        guard storedDirectories.contains(parent(path)) else { throw AppError.file(.notFound) }
        guard storedDirectories.insert(path).inserted else { throw AppError.file(.conflict) }
    }

    func removeItem(_ path: String) throws {
        let path = normalized(path)
        if storedFiles.removeValue(forKey: path) != nil { return }
        guard storedDirectories.contains(path) else { throw AppError.file(.notFound) }
        let prefix = path.isEmpty ? "" : path + "/"
        storedFiles = storedFiles.filter { !$0.key.hasPrefix(prefix) }
        storedDirectories = storedDirectories.filter { $0 != path && !$0.hasPrefix(prefix) }
    }

    func move(from source: String, to destination: String) throws {
        let source = normalized(source)
        let destination = normalized(destination)
        guard itemKind(path: destination) == nil,
              storedDirectories.contains(parent(destination)) else {
            throw AppError.file(.conflict)
        }
        if let data = storedFiles.removeValue(forKey: source) {
            storedFiles[destination] = data
        } else if storedDirectories.contains(source) {
            let prefix = source + "/"
            let directoryTail = storedDirectories.filter { $0 == source || $0.hasPrefix(prefix) }
            let fileTail = storedFiles.filter { $0.key.hasPrefix(prefix) }
            storedDirectories.subtract(directoryTail)
            storedFiles = storedFiles.filter { !$0.key.hasPrefix(prefix) }
            for directory in directoryTail {
                storedDirectories.insert(destination + String(directory.dropFirst(source.count)))
            }
            for (path, data) in fileTail {
                storedFiles[destination + String(path.dropFirst(source.count))] = data
            }
        } else {
            throw AppError.file(.notFound)
        }
        moveLog.append((source, destination))
    }

    func write(_ data: Data, path: String) throws {
        if let error = nextWriteError {
            nextWriteError = nil
            throw error
        }
        let path = normalized(path)
        guard storedDirectories.contains(parent(path)) else { throw AppError.file(.notFound) }
        storedFiles[path] = data
    }

    private func normalized(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .joined(separator: "/")
    }

    private func parent(_ path: String) -> String {
        normalized(path).split(separator: "/").dropLast().joined(separator: "/")
    }
}

private actor MigrationRepository: DownloadMaintenanceRepository {
    private var storedDownloads: [DownloadInfo]
    private var storedBindings: [Int64: DownloadDirectoryBinding]

    init(downloads: [DownloadInfo], bindings: [DownloadDirectoryBinding]) {
        storedDownloads = downloads
        storedBindings = Dictionary(uniqueKeysWithValues: bindings.map { ($0.gid, $0) })
    }

    func maintenanceDownloads() -> [DownloadInfo] { storedDownloads }
    func maintenanceDirectoryBindings() -> [DownloadDirectoryBinding] {
        storedBindings.values.sorted { $0.gid < $1.gid }
    }
    func restoreDownload(
        _ download: DownloadInfo,
        directoryBinding: DownloadDirectoryBinding
    ) {
        storedDownloads.removeAll { $0.gid == download.gid }
        storedDownloads.append(download)
        storedBindings[download.gid] = directoryBinding
    }
    func updateDownloadState(gid: Int64, state: DownloadState) -> Bool {
        guard let index = storedDownloads.firstIndex(where: { $0.gid == gid }) else { return false }
        storedDownloads[index].state = state
        return true
    }
    func deleteMaintenanceDirectoryBinding(gid: Int64) -> Bool {
        storedBindings.removeValue(forKey: gid) != nil
    }
    func setBinding(_ binding: DownloadDirectoryBinding) { storedBindings[binding.gid] = binding }
    func binding(gid: Int64) -> DownloadDirectoryBinding? { storedBindings[gid] }
}

private actor MigrationSynchronizer: DownloadStorageMigrationSynchronizing {
    private let repository: MigrationRepository

    init(repository: MigrationRepository) { self.repository = repository }

    func prepareForStorageMigration() {}
    func applyStorageMigrationBinding(
        gid: Int64,
        directoryName: String,
        smbProfileID: String?
    ) async {
        await repository.setBinding(DownloadDirectoryBinding(
            gid: gid,
            directoryName: directoryName,
            storageType: smbProfileID == nil
                ? DownloadDirectoryBinding.localStorageType
                : DownloadDirectoryBinding.smbStorageType,
            storageProfileID: smbProfileID
        ))
    }
}

private actor CountingSMBTransport: SMBResourceTransport {
    private let files: [String: Data]
    private var reads = 0

    init(files: [String: Data]) { self.files = files }

    func listFiles(relativeTo root: String) -> [SMBResourceEntry] {
        let prefix = root.isEmpty ? "" : root + "/"
        return files.compactMap { path, data in
            guard path.hasPrefix(prefix) else { return nil }
            return SMBResourceEntry(
                relativePath: String(path.dropFirst(prefix.count)),
                byteCount: Int64(data.count)
            )
        }
    }

    func fileDescriptor(at relativePath: String) -> SMBResourceEntry? {
        files[relativePath].map {
            SMBResourceEntry(relativePath: relativePath, byteCount: Int64($0.count))
        }
    }

    func readFile(at relativePath: String, range: GalleryResourceReadRange?) throws -> Data {
        reads += 1
        guard let data = files[relativePath] else { throw AppError.file(.notFound) }
        guard let range else { return data }
        let start = min(data.count, Int(range.offset))
        return data.subdata(in: start..<min(data.count, start + range.length))
    }

    func bodyReadCount() -> Int { reads }
}
