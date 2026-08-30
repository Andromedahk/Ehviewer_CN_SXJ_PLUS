import XCTest
import Domain
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DownloadCore

final class DownloadCoreTests: XCTestCase {
    func testCoordinatorAcceptsDownloadIntent() async throws {
        let coordinator = DownloadCoordinator()
        try await coordinator.submit(DownloadIntent(resourceID: "skeleton-resource"))
        XCTAssertEqual(DownloadCoreModule.name, "DownloadCore")
    }

    func testRemoteFileNamesAreSanitizedAndKeepAUsefulExtension() {
        XCTAssertEqual(
            RemoteFileDownloadService.sanitizedFileName("../bad/name", fallbackExtension: "torrent"),
            "_bad_name.torrent"
        )
        XCTAssertEqual(
            RemoteFileDownloadService.sanitizedFileName("gallery.zip", fallbackExtension: "zip"),
            "gallery.zip"
        )
    }

    func testRemoteFileDownloadStreamsIntoFilesVisibleDestination() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RemoteDownloadURLProtocol.self]
        let service = RemoteFileDownloadService(
            sessionConfiguration: configuration,
            destinationDirectory: directory
        )

        let result = try await service.download(RemoteFileDownloadRequest(
            sourceURL: URL(string: "https://example.test/file")!,
            suggestedFileName: "sample.torrent"
        ))

        XCTAssertEqual(result.fileURL.lastPathComponent, "sample.torrent")
        XCTAssertEqual(try Data(contentsOf: result.fileURL), Data("torrent bytes".utf8))
        XCTAssertEqual(result.byteCount, 13)
    }
}

private final class RemoteDownloadURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = Data("torrent bytes".utf8)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": String(data.count)]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
