import Domain
import XCTest
@testable import EHNetworking

final class GalleryTagMetadataRepositoryTests: XCTestCase {
    func testParsesTagsErrorsAndMissingMetadataInRequestOrder() throws {
        let data = Data(
            #"{"gmetadata":[{"gid":10,"tags":["artist:alice","language:chinese"]},{"gid":"11","error":"Key missing"}]}"#
                .utf8
        )
        let requests = [
            GalleryTagMetadataRequest(gid: 10, token: "a"),
            GalleryTagMetadataRequest(gid: 11, token: "b"),
            GalleryTagMetadataRequest(gid: 12, token: "c")
        ]

        let results = try EHGalleryTagMetadataRepository.parse(data, requests: requests)

        XCTAssertEqual(results.map(\.gid), [10, 11, 12])
        XCTAssertEqual(results[0].tags, ["artist:alice", "language:chinese"])
        XCTAssertEqual(results[1].errorMessage, "Key missing")
        XCTAssertEqual(results[2].errorMessage, "No metadata returned for this gallery")
    }

    func testRejectsMalformedGDataPayload() {
        XCTAssertThrowsError(
            try EHGalleryTagMetadataRepository.parse(
                Data(#"{"unexpected":[]}"#.utf8),
                requests: [GalleryTagMetadataRequest(gid: 10, token: "a")]
            )
        )
    }
}
