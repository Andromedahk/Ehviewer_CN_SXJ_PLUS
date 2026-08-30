import Foundation

public struct UserProfile: Codable, Equatable, Hashable, Sendable {
    public var displayName: String?
    public var avatar: String?

    public init(displayName: String? = nil, avatar: String? = nil) {
        self.displayName = displayName
        self.avatar = avatar
    }

    public var avatarURL: String? { avatar }
}

public struct EditableComment: Codable, Equatable, Hashable, Sendable {
    public let id: Int64
    public let comment: String

    public init(id: Int64, comment: String) {
        self.id = id
        self.comment = comment
    }
}

public struct CommentVote: Codable, Equatable, Hashable, Sendable {
    public let id: Int64
    public let score: Int
    public let vote: Int
    public let expectVote: Int

    public init(id: Int64, score: Int, vote: Int, expectVote: Int) {
        self.id = id
        self.score = score
        self.vote = vote
        self.expectVote = expectVote
    }
}

public struct GalleryRating: Codable, Equatable, Hashable, Sendable {
    public let rating: Double
    public let ratingCount: Int

    public init(rating: Double, ratingCount: Int) {
        self.rating = rating
        self.ratingCount = ratingCount
    }
}

public struct UserTag: Codable, Equatable, Hashable, Sendable {
    public var userTagId: String
    public var tagName: String?
    public var watched: Bool
    public var hidden: Bool
    public var color: String?
    public var tagWeight: Int

    public init(
        userTagId: String,
        tagName: String? = nil,
        watched: Bool = false,
        hidden: Bool = false,
        color: String? = nil,
        tagWeight: Int = 0
    ) {
        self.userTagId = userTagId
        self.tagName = tagName
        self.watched = watched
        self.hidden = hidden
        self.color = color
        self.tagWeight = tagWeight
    }

    public var id: Int64? {
        guard userTagId.hasPrefix("usertag_") else { return nil }
        return Int64(userTagId.dropFirst("usertag_".count))
    }
}

public struct UserTagList: Codable, Equatable, Hashable, Sendable {
    public var userTags: [UserTag]
    public var stageId: Int

    public init(userTags: [UserTag] = [], stageId: Int = 0) {
        self.userTags = userTags
        self.stageId = stageId
    }

    public var count: Int { userTags.count }

    public subscript(index: Int) -> UserTag {
        userTags[index]
    }
}

public enum ArchiverDownloadType: String, Codable, CaseIterable, Hashable, Sendable {
    case original = "org"
    case resample = "res"

    public var submissionTitle: String {
        switch self {
        case .original: "Download Original Archive"
        case .resample: "Download Resample Archive"
        }
    }
}
