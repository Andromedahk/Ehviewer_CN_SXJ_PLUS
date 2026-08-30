import Domain
import Foundation

public enum SiteRouteError: Error, Sendable, Equatable {
    case invalidGalleryIdentifier
    case invalidToken
    case invalidPageIndex
    case invalidURL
}

public enum SiteEndpoint: Sendable, Equatable {
    case root
    case api
    case home
    case popular
    case favorites
    case settings
    case myTags
    case watched
    case imageSearch
    case news
    case topList
    case forums
    case apiSignIn
    case signIn
    case register
    case gallery(gid: Int64, token: String, page: Int? = nil, allComments: Bool = false)
    case galleryPage(gid: Int64, pageToken: String, pageIndex: Int)
    case addFavorites(gid: Int64, token: String)
    case torrents(gid: Int64, token: String)
    case archive(gid: Int64, token: String, option: String? = nil)
    case wiki(tag: String)
}

public struct SiteRouteSnapshot: Sendable, Equatable {
    public let site: GallerySite
    public let galleryHost: String
    public let uploadHost: String
    public let forumsHost: String

    public var origin: String {
        "https://\(galleryHost)"
    }

    public var referer: String {
        origin
    }
}

/// Owns the selected gallery site and constructs every E-Hentai/ExHentai URL centrally.
/// Existing requests keep their URL; the first URL requested after `switchSite` uses the new site.
public actor SiteRouter {
    private var site: GallerySite

    public init(site: GallerySite = .eHentai) {
        self.site = site
    }

    public func selectedSite() -> GallerySite {
        site
    }

    public func switchSite(to site: GallerySite) {
        self.site = site
    }

    public func snapshot() -> SiteRouteSnapshot {
        Self.snapshot(for: site)
    }

    public func url(for endpoint: SiteEndpoint) throws -> URL {
        try Self.url(for: endpoint, site: site)
    }

    public static func snapshot(for site: GallerySite) -> SiteRouteSnapshot {
        switch site {
        case .eHentai:
            SiteRouteSnapshot(
                site: site,
                galleryHost: "e-hentai.org",
                uploadHost: "upld.e-hentai.org",
                forumsHost: "forums.e-hentai.org"
            )
        case .exHentai:
            SiteRouteSnapshot(
                site: site,
                galleryHost: "exhentai.org",
                uploadHost: "upld.exhentai.org",
                forumsHost: "forums.e-hentai.org"
            )
        }
    }

    public static func url(for endpoint: SiteEndpoint, site: GallerySite) throws -> URL {
        let route = snapshot(for: site)
        switch endpoint {
        case .root:
            return try makeURL(host: route.galleryHost, path: "/")
        case .api:
            return try makeURL(host: route.galleryHost, path: "/api.php")
        case .home:
            // Mirrors Android's EhUrl.getHomeUrl(): account quota always comes from E-Hentai.
            return try makeURL(host: "e-hentai.org", path: "/home.php")
        case .popular:
            return try makeURL(host: route.galleryHost, path: "/popular")
        case .favorites:
            return try makeURL(host: route.galleryHost, path: "/favorites.php")
        case .settings:
            return try makeURL(host: route.galleryHost, path: "/uconfig.php")
        case .myTags:
            return try makeURL(host: route.galleryHost, path: "/mytags")
        case .watched:
            return try makeURL(host: route.galleryHost, path: "/watched")
        case .imageSearch:
            let path = site == .eHentai ? "/image_lookup.php" : "/upld/image_lookup.php"
            return try makeURL(host: route.uploadHost, path: path)
        case .news:
            return try makeURL(host: "e-hentai.org", path: "/news.php")
        case .topList:
            return try makeURL(host: "e-hentai.org", path: "/toplist.php")
        case .forums:
            return try makeURL(host: route.forumsHost, path: "/")
        case .apiSignIn:
            return try makeURL(
                host: route.forumsHost,
                path: "/index.php",
                queryItems: [
                    URLQueryItem(name: "act", value: "Login"),
                    URLQueryItem(name: "CODE", value: "01")
                ]
            )
        case .signIn:
            return try makeURL(
                host: route.forumsHost,
                path: "/index.php",
                queryItems: [URLQueryItem(name: "act", value: "Login")]
            )
        case .register:
            return try makeURL(
                host: route.forumsHost,
                path: "/index.php",
                queryItems: [
                    URLQueryItem(name: "act", value: "Reg"),
                    URLQueryItem(name: "CODE", value: "00")
                ]
            )
        case let .gallery(gid, token, page, allComments):
            try validate(gid: gid, token: token)
            if let page, page < 0 {
                throw SiteRouteError.invalidPageIndex
            }
            var queryItems: [URLQueryItem] = []
            if let page {
                queryItems.append(URLQueryItem(name: "p", value: String(page)))
            }
            if allComments {
                queryItems.append(URLQueryItem(name: "hc", value: "1"))
            }
            return try makeURL(
                host: route.galleryHost,
                path: "/g/\(gid)/\(token)/",
                queryItems: queryItems
            )
        case let .galleryPage(gid, pageToken, pageIndex):
            try validate(gid: gid, token: pageToken)
            guard pageIndex >= 0, pageIndex < Int.max else {
                throw SiteRouteError.invalidPageIndex
            }
            return try makeURL(
                host: route.galleryHost,
                path: "/s/\(pageToken)/\(gid)-\(pageIndex + 1)"
            )
        case let .addFavorites(gid, token):
            try validate(gid: gid, token: token)
            return try makeURL(
                host: route.galleryHost,
                path: "/gallerypopups.php",
                queryItems: [
                    URLQueryItem(name: "gid", value: String(gid)),
                    URLQueryItem(name: "t", value: token),
                    URLQueryItem(name: "act", value: "addfav")
                ]
            )
        case let .torrents(gid, token):
            try validate(gid: gid, token: token)
            return try makeURL(
                host: route.galleryHost,
                path: "/gallerytorrents.php",
                queryItems: [
                    URLQueryItem(name: "gid", value: String(gid)),
                    URLQueryItem(name: "t", value: token)
                ]
            )
        case let .archive(gid, token, option):
            try validate(gid: gid, token: token)
            if let option {
                try validateOption(option)
            }
            var queryItems = [
                URLQueryItem(name: "gid", value: String(gid)),
                URLQueryItem(name: "token", value: token)
            ]
            if let option, !option.isEmpty {
                queryItems.append(URLQueryItem(name: "or", value: option))
            }
            return try makeURL(
                host: route.galleryHost,
                path: "/archiver.php",
                queryItems: queryItems
            )
        case let .wiki(tag):
            guard !tag.isEmpty else {
                throw SiteRouteError.invalidToken
            }
            var allowedCharacters = CharacterSet.urlPathAllowed
            allowedCharacters.remove(charactersIn: "/%?#")
            guard let encodedTag = tag.replacingOccurrences(of: " ", with: "_")
                .addingPercentEncoding(withAllowedCharacters: allowedCharacters) else {
                throw SiteRouteError.invalidToken
            }
            return try makeURL(host: "ehwiki.org", percentEncodedPath: "/wiki/\(encodedTag)")
        }
    }

    private static func validate(gid: Int64, token: String) throws {
        guard gid >= 0 else {
            throw SiteRouteError.invalidGalleryIdentifier
        }
        guard !token.isEmpty, token.utf8.allSatisfy(isASCIIAlphanumeric) else {
            throw SiteRouteError.invalidToken
        }
    }

    private static func validateOption(_ value: String) throws {
        guard value.utf8.allSatisfy({ isASCIIAlphanumeric($0) || $0 == 45 }) else {
            throw SiteRouteError.invalidToken
        }
    }

    private static func isASCIIAlphanumeric(_ value: UInt8) -> Bool {
        (value >= 48 && value <= 57)
            || (value >= 65 && value <= 90)
            || (value >= 97 && value <= 122)
    }

    private static func makeURL(
        host: String,
        path: String,
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw SiteRouteError.invalidURL
        }
        return url
    }

    private static func makeURL(host: String, percentEncodedPath: String) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.percentEncodedPath = percentEncodedPath
        guard let url = components.url else {
            throw SiteRouteError.invalidURL
        }
        return url
    }
}
