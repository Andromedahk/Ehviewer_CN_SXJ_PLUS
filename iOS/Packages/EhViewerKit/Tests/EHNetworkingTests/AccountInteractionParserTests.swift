import Domain
import Foundation
import XCTest
@testable import EHNetworking

final class AccountInteractionParserTests: XCTestCase {
    func testSignInParserCoversSuccessAndBothForumErrorLayouts() throws {
        XCTAssertEqual(
            try SignInParser.parse(Data("<p>You are now logged in as: fixture-user</p>".utf8)),
            "fixture-user"
        )

        for html in [
            "<h4>The error returned was:</h4>\n<p>Wrong password</p>",
            "<span class=\"postcolor\">Account is locked</span>"
        ] {
            XCTAssertThrowsError(try SignInParser.parse(Data(html.utf8))) { error in
                guard case let .serverMessage(message) = error as? GalleryParsingError else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertFalse(message.isEmpty)
            }
        }
    }

    func testProfileParserCoversClassicMarkupAndEscapedAndroidFixture() throws {
        let classic = Data("""
            <div id="profilename"><span>fixture-user</span></div>
            <div>separator</div>
            <div><img src="uploads/profile/photo.png"></div>
            """.utf8)
        XCTAssertEqual(
            try ProfileParser.parse(classic),
            UserProfile(
                displayName: "fixture-user",
                avatar: "https://forums.e-hentai.org/uploads/profile/photo.png"
            )
        )

        let escaped = try ProfileParser.parseNew(fixtureData("LoginProfile.html"))
        XCTAssertEqual(escaped.displayName, "brokendog")
        XCTAssertNil(escaped.avatar)

        let refused = try ProfileParser.parseNew(Data("ERR_CONNECTION_REFUSED".utf8))
        XCTAssertEqual(refused, UserProfile())
    }

    func testGalleryCommentsParserReusesDetailFixtureAndMapsCommentErrors() throws {
        let result = try GalleryCommentsParser.parse(fixtureData("GalleryDetail.html"))
        XCTAssertEqual(result.comments.count, 28)
        XCTAssertEqual(result.comments[1].id, 5_277_323)
        XCTAssertEqual(result.comments[1].score, -43)

        let error = Data("<div id=\"chd\"></div><p>Comment rejected</p>".utf8)
        XCTAssertThrowsError(try GalleryCommentsParser.parse(error)) { value in
            XCTAssertEqual(value as? GalleryParsingError, .serverMessage("Comment rejected"))
        }
    }

    func testEditableCommentParserPreservesWhitespaceAndMapsAPIError() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "comment_id": 1_253_922,
            "editable_comment": "<textarea name=\"commenttext_edit\">line 1\n  line &amp; 2</textarea>"
        ])
        XCTAssertEqual(
            try GetEditCommentParser.parse(data),
            EditableComment(id: 1_253_922, comment: "line 1\n  line & 2")
        )

        let error = Data(#"{"error":"This comment cannot be edited"}"#.utf8)
        XCTAssertThrowsError(try GetEditCommentParser.parse(error)) { value in
            XCTAssertEqual(
                value as? GalleryParsingError,
                .serverMessage("This comment cannot be edited")
            )
        }
    }

    func testVoteAndRatingParsersMatchAndroidAPIContracts() throws {
        let vote = try VoteCommentParser.parse(
            Data(#"{"comment_id":1253922,"comment_score":-19,"comment_vote":0}"#.utf8),
            vote: -1
        )
        XCTAssertEqual(
            vote,
            CommentVote(id: 1_253_922, score: -19, vote: 0, expectVote: -1)
        )

        let rating = try RateGalleryParser.parse(
            Data(#"{"rating_avg":4.67,"rating_cnt":321}"#.utf8)
        )
        XCTAssertEqual(rating.rating, 4.67, accuracy: 0.000_1)
        XCTAssertEqual(rating.ratingCount, 321)

        XCTAssertThrowsError(try RateGalleryParser.parse(Data(#"{"rating_avg":4.5}"#.utf8))) {
            XCTAssertEqual($0 as? GalleryParsingError, .invalidJSON)
        }
    }

    func testFavoriteModificationUsesCanonicalFavoritesFixture() throws {
        let result = try FavoriteModificationParser.parse(
            fixtureData("FavoritesListParser.html")
        )
        XCTAssertEqual(result.categories.count, 10)
        XCTAssertEqual(result.categories[0].name, "Favorites 0")
        XCTAssertEqual(result.list.galleries.count, 50)

        XCTAssertNoThrow(try FavoriteModificationParser.parseAcknowledgement(Data()))
        XCTAssertThrowsError(try FavoriteModificationParser.parseAcknowledgement(
            Data("<div class=\"d\"><p>Favorite update failed</p></div>".utf8)
        )) { error in
            XCTAssertEqual(
                error as? GalleryParsingError,
                .serverMessage("Favorite update failed")
            )
        }
    }

    func testMyTagsParserUsesOriginalAndroidFixture() throws {
        let result = try MyTagListParser.parse(fixtureData("MyTagList.html"))

        XCTAssertEqual(result.count, 10)
        XCTAssertEqual(result.stageId, 0)
        XCTAssertEqual(result[0].userTagId, "usertag_3437")
        XCTAssertEqual(result[0].id, 3_437)
        XCTAssertEqual(result[0].tagName, "language:chinese")
        XCTAssertTrue(result[0].watched)
        XCTAssertFalse(result[0].hidden)
        XCTAssertEqual(result[0].color, "#default")
        XCTAssertEqual(result[0].tagWeight, 10)
        XCTAssertEqual(result[9].tagName, "female:teacher")
        XCTAssertTrue(result.userTags.allSatisfy(\.watched))
        XCTAssertTrue(result.userTags.allSatisfy { !$0.hidden })
    }

    func testAccountFixtureManifestRetainsEveryOriginalRegressionSample() throws {
        let manifest = try JSONSerialization.jsonObject(
            with: fixtureData("parser-fixtures.json", subdirectory: "Fixtures")
        ) as? [String: Any]
        let files = try XCTUnwrap(manifest?["files"] as? [String])
        for file in [
            "LoginProfile.html", "MyTagList.html", "GalleryDetail.html",
            "FavoritesListParser.html"
        ] {
            XCTAssertTrue(files.contains(file), file)
        }
    }

    private func fixtureData(
        _ name: String,
        subdirectory: String = "Fixtures/Parser"
    ) throws -> Data {
        let candidates = [subdirectory, "Resources/\(subdirectory)"]
        for candidate in candidates {
            if let url = Bundle.module.url(
                forResource: name,
                withExtension: nil,
                subdirectory: candidate
            ) {
                return try Data(contentsOf: url)
            }
        }
        throw GalleryParsingError.missingRequiredElement(
            "fixture \(subdirectory)/\(name)"
        )
    }
}
