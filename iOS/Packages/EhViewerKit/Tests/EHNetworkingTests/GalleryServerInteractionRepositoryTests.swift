import Domain
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import EHNetworking

final class GalleryServerInteractionRepositoryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        InteractionURLProtocol.state.reset()
    }

    override func tearDown() {
        InteractionURLProtocol.state.reset()
        super.tearDown()
    }

    func testFavoriteAndCommentFormsMatchAndroidFieldNames() async throws {
        let repository = makeRepository()
        InteractionURLProtocol.state.enqueue(Data())
        InteractionURLProtocol.state.enqueue(Data("<html><div id=\"cdiv\"></div></html>".utf8))
        InteractionURLProtocol.state.enqueue(Data("<html><div id=\"cdiv\"></div></html>".utf8))

        try await repository.setFavorite(
            gid: 42,
            token: "0123456789",
            category: 3,
            note: "my note"
        )
        _ = try await repository.submitComment(
            gid: 42,
            token: "0123456789",
            comment: "new comment",
            commentID: nil
        )
        _ = try await repository.submitComment(
            gid: 42,
            token: "0123456789",
            comment: "edited comment",
            commentID: 77
        )

        let requests = InteractionURLProtocol.state.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].url?.path, "/gallerypopups.php")
        XCTAssertEqual(form(requests[0]), [
            "favcat": "3", "favnote": "my note", "submit": "Apply Changes", "update": "1"
        ])
        XCTAssertEqual(form(requests[1]), ["commenttext_new": "new comment"])
        XCTAssertEqual(form(requests[2]), [
            "commenttext_edit": "edited comment", "edit_comment": "77"
        ])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Origin"), "https://e-hentai.org")
        XCTAssertEqual(requests[1].httpMethod, "POST")
    }

    func testVoteAPIAndMyTagsMutationsUseExpectedJSONAndEncodedArrayField() async throws {
        let repository = makeRepository()
        InteractionURLProtocol.state.enqueue(Data(#"{"comment_id":77,"comment_score":12,"comment_vote":1}"#.utf8))
        InteractionURLProtocol.state.enqueue(Data("<html><div id=\"usertags_outer\"></div></html>".utf8))
        InteractionURLProtocol.state.enqueue(Data("<html><div id=\"usertags_outer\"></div></html>".utf8))

        let vote = try await repository.voteComment(
            gid: 42,
            token: "0123456789",
            apiUID: 123,
            apiKey: "secret",
            commentID: 77,
            vote: 1
        )
        _ = try await repository.addMyTag(
            name: "female:teacher",
            watched: true,
            hidden: false,
            color: "#3377FF",
            weight: 10
        )
        _ = try await repository.deleteMyTag(UserTag(
            userTagId: "usertag_3437",
            tagName: "language:chinese",
            watched: true,
            tagWeight: 10
        ))

        XCTAssertEqual(vote.score, 12)
        let requests = InteractionURLProtocol.state.requests
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: try XCTUnwrap(requests[0].httpBody)) as? [String: Any]
        )
        XCTAssertEqual(object["method"] as? String, "votecomment")
        XCTAssertEqual((object["apiuid"] as? NSNumber)?.int64Value, 123)
        XCTAssertEqual((object["comment_id"] as? NSNumber)?.int64Value, 77)
        XCTAssertEqual((object["comment_vote"] as? NSNumber)?.intValue, 1)
        XCTAssertEqual(requests[0].url?.path, "/api.php")

        let add = form(requests[1])
        XCTAssertEqual(add["usertag_action"], "add")
        XCTAssertEqual(add["tagname_new"], "female:teacher")
        XCTAssertEqual(add["tagwatch_new"], "on")
        XCTAssertEqual(add["tagcolor_new"], "#3377FF")
        let delete = form(requests[2])
        XCTAssertEqual(delete["usertag_action"], "mass")
        XCTAssertEqual(delete["modify_usertags[]"], "3437")
        XCTAssertEqual(delete["usertag_target"], "0")
    }

    func testArchiveRequestAndArchiverContinuationResolveFinalDownloadURL() async throws {
        let repository = makeRepository()
        InteractionURLProtocol.state.enqueue(Data("accepted".utf8))
        InteractionURLProtocol.state.enqueue(Data(#"<script>document.location = "https://e-hentai.org/continue"</script>"#.utf8))
        InteractionURLProtocol.state.enqueue(Data(#"<a href="/archive/file.zip">Click Here To Start Downloading</a>"#.utf8))

        try await repository.requestHAtHArchive(
            gid: 42,
            token: "0123456789",
            parameterOr: "475687-4d0aae5d32a448278ccdf0e8ac7bd32578e76479",
            resolution: "1280"
        )
        let finalURL = try await repository.prepareArchiverDownload(
            gid: 42,
            token: "0123456789",
            actionURL: "https://e-hentai.org/archiver.php?gid=42&token=0123456789",
            type: .original
        )

        XCTAssertEqual(finalURL, "https://e-hentai.org/archive/file.zip")
        let requests = InteractionURLProtocol.state.requests
        XCTAssertEqual(form(requests[0])["hathdl_xres"], "1280")
        XCTAssertTrue(requests[0].url?.query?.contains("or=475687-4d0aae5d32a448278ccdf0e8ac7bd32578e76479") == true)
        XCTAssertEqual(form(requests[1]), [
            "dltype": "org", "dlcheck": "Download Original Archive"
        ])
        XCTAssertEqual(requests[2].url?.path, "/continue")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Referer"), "https://e-hentai.org")
    }

    private func makeRepository() -> EHGalleryServerInteractionRepository {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InteractionURLProtocol.self]
        configuration.urlCache = nil
        return EHGalleryServerInteractionRepository(client: EhAPIClient(
            sessionConfiguration: configuration,
            urlCache: URLCache(memoryCapacity: 0, diskCapacity: 0)
        ))
    }

    private func form(_ request: URLRequest) -> [String: String] {
        var components = URLComponents()
        components.percentEncodedQuery = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })
    }
}

private final class InteractionURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Data] = []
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

    func enqueue(_ data: Data) {
        lock.withLock { responses.append(data) }
    }

    func take(for request: URLRequest) -> Data {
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
            return responses.isEmpty ? Data() : responses.removeFirst()
        }
    }
}

private final class InteractionURLProtocol: URLProtocol {
    static let state = InteractionURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = Self.state.take(for: request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/html; charset=utf-8"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
