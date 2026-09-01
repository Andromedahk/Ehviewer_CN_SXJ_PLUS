import Domain
import Foundation
import XCTest
@testable import DownloadCore

final class LocalGalleryTagServiceTests: XCTestCase {
    func testNewDownloadWritesExtagAndOfflineIndex() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var gallery = Gallery(gid: 41)
        gallery.token = "token-41"
        gallery.simpleTags = ["Artist:Alice", "language:chinese"]
        let download = DownloadInfo(gallery: gallery)
        let store = LocalTagMemoryStore(downloads: [download])
        let service = try LocalGalleryTagService(
            repository: store,
            downloadRepository: store,
            metadataRepository: LocalTagMetadataStub(responses: [:]),
            rootURL: root,
            burstDelay: .zero
        )

        await service.saveTags(for: gallery, groups: [])

        let indexed = await store.storedTags(gid: gallery.gid)
        XCTAssertEqual(indexed, ["artist:alice", "language:chinese"])
        let url = root
            .appendingPathComponent("41/metadata/41.extag", isDirectory: false)
        let snapshot = try JSONDecoder().decode(
            LocalGalleryTagSnapshot.self,
            from: Data(contentsOf: url)
        )
        XCTAssertEqual(snapshot.tags.map(\.qualified), indexed)
    }

    func testBatchUpdatePersistsSuccessAndDeterministicStatusTag() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var firstGallery = Gallery(gid: 51)
        firstGallery.token = "token-51"
        var missingTokenGallery = Gallery(gid: 52)
        missingTokenGallery.token = nil
        let store = LocalTagMemoryStore(downloads: [
            DownloadInfo(gallery: firstGallery),
            DownloadInfo(gallery: missingTokenGallery)
        ])
        let metadata = LocalTagMetadataStub(responses: [
            51: GalleryTagMetadataResult(
                gid: 51,
                tags: ["artist:updated", "language:english"]
            )
        ])
        let service = try LocalGalleryTagService(
            repository: store,
            downloadRepository: store,
            metadataRepository: metadata,
            rootURL: root,
            burstDelay: .zero
        )

        try await service.start(mode: .all)
        let succeeded = await service.performBackgroundMaintenance()
        let final = await service.snapshot()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(final?.state, .completed)
        XCTAssertEqual(final?.completed, 2)
        XCTAssertEqual(final?.statusTagged, 1)
        let updatedTags = await store.storedTags(gid: 51)
        XCTAssertEqual(updatedTags, ["artist:updated", "language:english"])
        let statusTags = await store.storedTags(gid: 52)
        XCTAssertEqual(statusTags, ["status:missing gallery token [34b64a71]"])
    }

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalGalleryTagServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private actor LocalTagMetadataStub: GalleryTagMetadataRepository {
    let responses: [Int64: GalleryTagMetadataResult]

    init(responses: [Int64: GalleryTagMetadataResult]) {
        self.responses = responses
    }

    func fetchGalleryTagMetadata(
        _ requests: [GalleryTagMetadataRequest]
    ) async throws -> [GalleryTagMetadataResult] {
        requests.map {
            responses[$0.gid] ?? GalleryTagMetadataResult(
                gid: $0.gid,
                errorMessage: "No metadata returned for this gallery"
            )
        }
    }
}

private actor LocalTagMemoryStore: DownloadRepository, LocalGalleryTagRepository {
    private var downloadValues: [DownloadInfo]
    private var tagsByGID: [Int64: [String]] = [:]
    private var updateSnapshot: LocalTagUpdateSnapshot?
    private var updateItems: [LocalTagUpdateItem] = []
    private var nextPosition = 0

    init(downloads: [DownloadInfo]) {
        downloadValues = downloads
    }

    func storedTags(gid: Int64) -> [String] { tagsByGID[gid] ?? [] }

    func download(gid: Int64) async throws -> DownloadInfo? {
        downloadValues.first { $0.gid == gid }
    }

    func downloads(state: DownloadState?, label: String?) async throws -> [DownloadInfo] {
        downloadValues.filter { value in
            (state == nil || value.state == state) && (label == nil || value.label == label)
        }
    }

    func upsertDownload(_ download: DownloadInfo) async throws {
        downloadValues.removeAll { $0.gid == download.gid }
        downloadValues.append(download)
    }

    func deleteDownload(gid: Int64, deleteDirectoryBinding: Bool) async throws -> Bool {
        let before = downloadValues.count
        downloadValues.removeAll { $0.gid == gid }
        tagsByGID.removeValue(forKey: gid)
        return downloadValues.count != before
    }

    func directoryBinding(gid: Int64) async throws -> DownloadDirectoryBinding? { nil }
    func upsertDirectoryBinding(_ binding: DownloadDirectoryBinding) async throws {}
    func downloadLabels() async throws -> [DownloadLabelRecord] { [] }
    func addDownloadLabel(_ label: String, time: Int64) async throws -> DownloadLabelRecord {
        DownloadLabelRecord(label: label, time: time)
    }
    func renameDownloadLabel(id: Int64, to newName: String) async throws {}
    func deleteDownloadLabel(id: Int64, movingDownloadsTo replacement: String?) async throws {}

    func replaceLocalTags(gid: Int64, tags: [String], updatedAt: Int64) async throws {
        let normalized = LocalGalleryTag.normalized(tags).map(\.qualified).sorted()
        tagsByGID[gid] = normalized
        if let index = downloadValues.firstIndex(where: { $0.gid == gid }) {
            downloadValues[index].simpleTags = normalized
        }
    }

    func removeLocalTags(gid: Int64) async throws { tagsByGID.removeValue(forKey: gid) }
    func localTags(gid: Int64) async throws -> [String] { tagsByGID[gid] ?? [] }
    func hasLocalTags(gid: Int64) async throws -> Bool { !(tagsByGID[gid] ?? []).isEmpty }
    func searchLocalTags(_ query: String) async throws -> Set<Int64> {
        let terms = LocalGalleryTag.searchTerms(in: query)
        return Set(tagsByGID.compactMap { gid, tags in
            let text = tags.joined(separator: "\n")
            return terms.allSatisfy(text.contains) ? gid : nil
        })
    }
    func rebuildLocalTagIndex() async throws {}

    func localTagUpdateSnapshot() async throws -> LocalTagUpdateSnapshot? { updateSnapshot }

    func createLocalTagUpdate(
        mode: LocalTagUpdateMode,
        downloads: [DownloadInfo]
    ) async throws -> LocalTagUpdateSnapshot {
        let selected = downloads.filter { mode == .all || (tagsByGID[$0.gid] ?? []).isEmpty }
        updateItems = selected.enumerated().map {
            LocalTagUpdateItem(position: $0.offset, gid: $0.element.gid, token: $0.element.token)
        }
        nextPosition = 0
        let snapshot = LocalTagUpdateSnapshot(
            mode: mode,
            state: .paused,
            total: selected.count,
            updatedAt: 1
        )
        updateSnapshot = snapshot
        return snapshot
    }

    func nextLocalTagUpdateItems(limit: Int) async throws -> [LocalTagUpdateItem] {
        Array(updateItems.dropFirst(nextPosition).prefix(limit))
    }

    func setLocalTagUpdateState(
        _ state: LocalTagUpdateState,
        errorMessage: String?
    ) async throws {
        guard let old = updateSnapshot else { return }
        updateSnapshot = LocalTagUpdateSnapshot(
            mode: old.mode,
            state: state,
            total: old.total,
            completed: old.completed,
            statusTagged: old.statusTagged,
            currentGID: old.currentGID,
            errorMessage: errorMessage,
            updatedAt: old.updatedAt + 1
        )
    }

    func setLocalTagUpdateCurrentGID(_ gid: Int64?) async throws {
        guard let old = updateSnapshot else { return }
        updateSnapshot = LocalTagUpdateSnapshot(
            mode: old.mode,
            state: old.state,
            total: old.total,
            completed: old.completed,
            statusTagged: old.statusTagged,
            currentGID: gid,
            errorMessage: old.errorMessage,
            updatedAt: old.updatedAt + 1
        )
    }

    func completeLocalTagUpdateItem(
        _ item: LocalTagUpdateItem,
        statusTagged: Bool
    ) async throws {
        guard let old = updateSnapshot else { return }
        nextPosition = item.position + 1
        updateSnapshot = LocalTagUpdateSnapshot(
            mode: old.mode,
            state: old.state,
            total: old.total,
            completed: old.completed + 1,
            statusTagged: old.statusTagged + (statusTagged ? 1 : 0),
            currentGID: nil,
            errorMessage: nil,
            updatedAt: old.updatedAt + 1
        )
    }
}
