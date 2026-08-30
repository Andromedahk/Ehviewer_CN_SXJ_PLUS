import Domain
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import EHNetworking

final class EHReaderPageNetworkTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ReaderURLProtocol.state.reset()
    }

    override func tearDown() {
        ReaderURLProtocol.state.reset()
        super.tearDown()
    }

    func testFetchTokenPageBuildsSpiderInfoFromGalleryPreviews() async throws {
        ReaderURLProtocol.state.enqueue(data: try fixtureData("GalleryDetail.html"))
        var gallery = Gallery(gid: 3_101_249)
        gallery.token = "7fb0ea5a0e"

        let page = try await makeNetwork().fetchTokenPage(gallery: gallery, previewPage: 0)

        XCTAssertEqual(page.pageCount, 838)
        XCTAssertEqual(page.previewPageCount, 42)
        XCTAssertEqual(page.previewPerPage, 20)
        XCTAssertEqual(page.pageTokens[0], "c78aece64f")
        let request = try XCTUnwrap(ReaderURLProtocol.state.requests.first)
        XCTAssertEqual(request.url?.path, "/g/3101249/7fb0ea5a0e")
        XCTAssertEqual(request.url?.query, "p=0")
    }

    func testResolvePageUsesHTMLForShowKeyThenAPIWithAndroidFields() async throws {
        ReaderURLProtocol.state.enqueue(data: try fixtureData("GalleryPageParserTest.html"))
        ReaderURLProtocol.state.enqueue(
            data: try fixtureData("GalleryPageApiParserTest.json"),
            contentType: "application/json"
        )
        var gallery = Gallery(gid: 1_363_978)
        gallery.token = "0123456789"

        let html = try await makeNetwork().resolvePage(
            gallery: gallery,
            index: 9,
            pageToken: "aaaaaaaaaa",
            previousPageToken: "bbbbbbbbbb",
            showKey: nil,
            forceHTML: false,
            prefersOriginal: true
        )
        XCTAssertEqual(html.showKey, "ghz0e5m98a4")
        XCTAssertTrue(html.imageURL.contains("nl=26664-430636"))
        XCTAssertTrue(html.permitsRedirect)

        _ = try await makeNetwork().resolvePage(
            gallery: gallery,
            index: 10,
            pageToken: "cccccccccc",
            previousPageToken: "aaaaaaaaaa",
            showKey: "ghz0e5m98a4",
            forceHTML: false,
            prefersOriginal: false
        )
        let requests = ReaderURLProtocol.state.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].url?.path, "/api.php")
        XCTAssertEqual(
            requests[1].value(forHTTPHeaderField: "Referer"),
            "https://e-hentai.org/s/aaaaaaaaaa/1363978-10"
        )
        let body = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: try XCTUnwrap(requests[1].httpBody))
                as? [String: Any]
        )
        XCTAssertEqual(body["method"] as? String, "showpage")
        XCTAssertEqual((body["gid"] as? NSNumber)?.int64Value, 1_363_978)
        XCTAssertEqual((body["page"] as? NSNumber)?.intValue, 11)
        XCTAssertEqual(body["imgkey"] as? String, "cccccccccc")
        XCTAssertEqual(body["showkey"] as? String, "ghz0e5m98a4")
    }

    func testDownloadPageReportsBytesAndPreservesImageMetadata() async throws {
        let image = Data([0xFF, 0xD8, 0xFF, 0x01, 0xFF, 0xD9])
        ReaderURLProtocol.state.enqueue(data: image, contentType: "image/jpeg")
        let recorder = ReaderProgressRecorder()

        let payload = try await makeNetwork().downloadPage(ReaderResolvedPage(
            imageURL: "https://images.example/1.jpg",
            refererURL: "https://e-hentai.org/s/token/42-1"
        )) { value in
            await recorder.append(value)
        }
        let values = await recorder.values()

        XCTAssertEqual(payload.data, image)
        XCTAssertEqual(payload.contentType, "image/jpeg")
        XCTAssertEqual(payload.fileExtension, "jpg")
        XCTAssertEqual(values.last?.receivedBytes, Int64(image.count))
        XCTAssertEqual(values.last?.totalBytes, Int64(image.count))
        XCTAssertEqual(
            ReaderURLProtocol.state.requests.first?.value(forHTTPHeaderField: "Referer"),
            "https://e-hentai.org/s/token/42-1"
        )
    }

    private func makeNetwork() -> EHReaderPageNetwork {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReaderURLProtocol.self]
        configuration.urlCache = nil
        let client = EhAPIClient(
            sessionConfiguration: configuration,
            urlCache: URLCache(memoryCapacity: 0, diskCapacity: 0)
        )
        return EHReaderPageNetwork(client: client)
    }

    private func fixtureData(_ name: String) throws -> Data {
        for directory in ["Fixtures/Parser", "Resources/Fixtures/Parser"] {
            if let url = Bundle.module.url(
                forResource: name,
                withExtension: nil,
                subdirectory: directory
            ) {
                return try Data(contentsOf: url)
            }
        }
        throw GalleryParsingError.missingRequiredElement("fixture \(name)")
    }
}

private actor ReaderProgressRecorder {
    private var recorded: [ReaderDownloadProgress] = []

    func append(_ value: ReaderDownloadProgress) {
        recorded.append(value)
    }

    func values() -> [ReaderDownloadProgress] {
        recorded
    }
}

private struct ReaderStubbedResponse {
    let data: Data
    let contentType: String
}

private final class ReaderURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [ReaderStubbedResponse] = []
    private var recordedRequests: [URLRequest] = []

    var requests: [URLRequest] {
        lock.withLock { recordedRequests }
    }

    func reset() {
        lock.withLock {
            responses.removeAll()
            recordedRequests.removeAll()
        }
    }

    func enqueue(data: Data, contentType: String = "text/html; charset=utf-8") {
        lock.withLock {
            responses.append(ReaderStubbedResponse(data: data, contentType: contentType))
        }
    }

    func take(for request: URLRequest) -> ReaderStubbedResponse {
        lock.withLock {
            var recorded = request
            if recorded.httpBody == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var body = Data()
                var buffer = [UInt8](repeating: 0, count: 4_096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    body.append(buffer, count: count)
                }
                recorded.httpBody = body
            }
            recordedRequests.append(recorded)
            return responses.isEmpty
                ? ReaderStubbedResponse(data: Data(), contentType: "text/plain")
                : responses.removeFirst()
        }
    }
}

private final class ReaderURLProtocol: URLProtocol {
    static let state = ReaderURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let result = Self.state.take(for: request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": result.contentType,
                "Content-Length": String(result.data.count)
            ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
