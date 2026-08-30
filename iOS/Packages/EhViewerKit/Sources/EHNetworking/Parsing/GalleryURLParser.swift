import Domain
import Foundation

public enum GalleryDetailURLParser {
    public static func parse(
        _ value: String,
        strict: Bool = true
    ) -> GalleryDetailURLResult? {
        let pattern = strict
            ? #"https?://(?:exhentai\.org|e-hentai\.org|lofi\.e-hentai\.org)/(?:g|mpv)/(\d+)/([0-9a-f]{10})"#
            : #"(\d+)/([0-9a-f]{10})(?:[^0-9a-f]|$)"#
        guard let match = ParsingSupport.firstMatch(pattern, in: value),
              match.count >= 3,
              let gid = Int64(match[1]), gid >= 0 else {
            return nil
        }
        return GalleryDetailURLResult(gid: gid, token: match[2])
    }
}

public enum GalleryPageURLParser {
    public static func parse(
        _ value: String,
        strict: Bool = true
    ) -> GalleryPageURLResult? {
        let pattern = strict
            ? #"https?://(?:exhentai\.org|e-hentai\.org|lofi\.e-hentai\.org)/s/([0-9a-f]{10})/(\d+)-(\d+)"#
            : #"([0-9a-f]{10})/(\d+)-(\d+)"#
        guard let match = ParsingSupport.firstMatch(pattern, in: value),
              match.count >= 4,
              let gid = Int64(match[2]), gid >= 0,
              let oneBasedPage = Int(match[3]), oneBasedPage > 0 else {
            return nil
        }
        return GalleryPageURLResult(
            gid: gid,
            pageToken: match[1],
            page: oneBasedPage - 1
        )
    }
}

public typealias GalleryDetailUrlParser = GalleryDetailURLParser
public typealias GalleryPageUrlParser = GalleryPageURLParser
