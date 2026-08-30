import Domain
import Foundation

public enum GalleryCommentsParser {
    public static func parse(_ data: Data) throws -> CommentList {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        if source.contains("This page requires you to log on.</p>") {
            throw GalleryParsingError.authenticationRequired
        }
        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }

        if let message = document.root.firstElement(withID: "chd")?
            .nextElementSibling.flatMap({ $0.tagName == "p" ? $0.text.nonEmpty : nil })
            ?? document.root.firstElement(where: { $0.hasClass("d") })?
            .firstElement(named: "p")?.text.nonEmpty {
            throw GalleryParsingError.serverMessage(message)
        }
        return GalleryDetailParser.parseComments(document.root)
    }
}

public enum GetEditCommentParser {
    public static func parse(_ data: Data) throws -> EditableComment {
        let object = try APIResponseSupport.object(from: data)
        try APIResponseSupport.throwServerError(in: object)
        guard let id = APIResponseSupport.int64(object["comment_id"]),
              let fragment = object["editable_comment"] as? String else {
            throw GalleryParsingError.invalidJSON
        }

        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: Data(fragment.utf8))
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
        guard let textarea = document.root.firstElement(where: {
            $0.tagName == "textarea"
                && $0.attribute("name")?.caseInsensitiveCompare("commenttext_edit") == .orderedSame
        }) else {
            throw GalleryParsingError.missingRequiredElement("editable comment textarea")
        }
        return EditableComment(id: id, comment: textarea.wholeText)
    }
}

public enum VoteCommentParser {
    public static func parse(_ data: Data, vote expectedVote: Int) throws -> CommentVote {
        let object = try APIResponseSupport.object(from: data)
        try APIResponseSupport.throwServerError(in: object)
        guard let id = APIResponseSupport.int64(object["comment_id"]),
              let score = APIResponseSupport.int(object["comment_score"]),
              let vote = APIResponseSupport.int(object["comment_vote"]) else {
            throw GalleryParsingError.invalidJSON
        }
        return CommentVote(id: id, score: score, vote: vote, expectVote: expectedVote)
    }
}

public enum RateGalleryParser {
    public static func parse(_ data: Data) throws -> GalleryRating {
        let object = try APIResponseSupport.object(from: data)
        try APIResponseSupport.throwServerError(in: object)
        guard let rating = APIResponseSupport.double(object["rating_avg"]),
              let ratingCount = APIResponseSupport.int(object["rating_cnt"]) else {
            throw GalleryParsingError.invalidJSON
        }
        return GalleryRating(rating: rating, ratingCount: ratingCount)
    }
}

/// Batch favorite edits return the complete favorites page. Keeping this wrapper delegates that
/// response to the canonical parser and prevents the edit flow from drifting from list loading.
public enum FavoriteModificationParser {
    public static func parse(_ data: Data) throws -> FavoritesResult {
        try FavoritesParser.parse(data)
    }

    /// Add/remove dialogs may return an empty acknowledgement. Any standard E-Hentai error box is
    /// still surfaced as a typed server error.
    public static func parseAcknowledgement(_ data: Data) throws {
        guard !data.isEmpty else { return }
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        if source.contains("This page requires you to log on.</p>") {
            throw GalleryParsingError.authenticationRequired
        }
        let document = try HTMLDocument(data: data)
        if let message = document.root.firstElement(where: { $0.hasClass("d") })?
            .firstElement(named: "p")?.text.nonEmpty {
            throw GalleryParsingError.serverMessage(message)
        }
    }
}

private enum APIResponseSupport {
    static func object(from data: Data) throws -> [String: Any] {
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw GalleryParsingError.invalidJSON
            }
            return object
        } catch let error as GalleryParsingError {
            throw error
        } catch {
            throw GalleryParsingError.invalidJSON
        }
    }

    static func throwServerError(in object: [String: Any]) throws {
        if let message = object["error"] as? String, !message.isEmpty {
            throw GalleryParsingError.serverMessage(message)
        }
    }

    static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let value = value as? String { return Int64(value) }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
