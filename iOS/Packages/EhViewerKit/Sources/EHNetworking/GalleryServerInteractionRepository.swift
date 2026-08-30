import Domain
import Foundation

public struct EHGalleryServerInteractionRepository: GalleryServerInteractionRepository, Sendable {
    private let client: EhAPIClient

    public init(client: EhAPIClient) {
        self.client = client
    }

    public func fetchFavoriteCategories(forceRefresh: Bool) async throws -> [FavoriteCategorySummary] {
        try await mapped {
            let response = try await client.execute(
                .favorites,
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try FavoritesParser.parse(response.data).categories
        }
    }

    public func setFavorite(
        gid: Int64,
        token: String,
        category: Int?,
        note: String?
    ) async throws {
        try await mapped {
            if let category, !(0...9).contains(category) {
                throw GalleryParsingError.serverMessage("Invalid favorite category")
            }
            let site = await client.selectedSite()
            let route = SiteRouter.snapshot(for: site)
            let url = try SiteRouter.url(for: .addFavorites(gid: gid, token: token), site: site)
            let body = formBody([
                URLQueryItem(name: "favcat", value: category.map(String.init) ?? "favdel"),
                URLQueryItem(name: "favnote", value: String((note ?? "").prefix(250))),
                URLQueryItem(name: "submit", value: "Apply Changes"),
                URLQueryItem(name: "update", value: "1")
            ])
            let response = try await client.execute(mutation(
                url: url,
                referer: url,
                origin: route.origin,
                body: body
            ))
            try FavoriteModificationParser.parseAcknowledgement(response.data)
        }
    }

    public func fetchComments(
        gid: Int64,
        token: String,
        allComments: Bool,
        forceRefresh: Bool
    ) async throws -> CommentList {
        try await mapped {
            let response = try await client.execute(
                .gallery(gid: gid, token: token, allComments: allComments),
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try GalleryCommentsParser.parse(response.data)
        }
    }

    public func fetchEditableComment(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        commentID: Int64
    ) async throws -> EditableComment {
        try await apiMutation(
            method: "geteditcomment",
            gid: gid,
            token: token,
            apiUID: apiUID,
            apiKey: apiKey,
            extra: ["comment_id": commentID],
            parser: GetEditCommentParser.parse
        )
    }

    public func submitComment(
        gid: Int64,
        token: String,
        comment: String,
        commentID: Int64?
    ) async throws -> CommentList {
        try await mapped {
            let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw GalleryParsingError.serverMessage("Comment cannot be empty")
            }
            let site = await client.selectedSite()
            let route = SiteRouter.snapshot(for: site)
            let url = try SiteRouter.url(for: .gallery(gid: gid, token: token), site: site)
            var fields: [URLQueryItem]
            if let commentID {
                fields = [
                    URLQueryItem(name: "commenttext_edit", value: trimmed),
                    URLQueryItem(name: "edit_comment", value: String(commentID))
                ]
            } else {
                fields = [URLQueryItem(name: "commenttext_new", value: trimmed)]
            }
            let response = try await client.execute(mutation(
                url: url,
                referer: url,
                origin: route.origin,
                body: formBody(fields)
            ))
            return try GalleryCommentsParser.parse(response.data)
        }
    }

    public func voteComment(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        commentID: Int64,
        vote: Int
    ) async throws -> CommentVote {
        guard vote == -1 || vote == 1 else { throw AppError.remoteProtocolChanged }
        return try await apiMutation(
            method: "votecomment",
            gid: gid,
            token: token,
            apiUID: apiUID,
            apiKey: apiKey,
            extra: ["comment_id": commentID, "comment_vote": vote]
        ) { data in
            try VoteCommentParser.parse(data, vote: vote)
        }
    }

    public func fetchMyTags(forceRefresh: Bool) async throws -> UserTagList {
        try await mapped {
            let response = try await client.execute(
                .myTags,
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try MyTagListParser.parse(response.data)
        }
    }

    public func addMyTag(
        name: String,
        watched: Bool,
        hidden: Bool,
        color: String?,
        weight: Int
    ) async throws -> UserTagList {
        try await mapped {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw GalleryParsingError.serverMessage("Tag name cannot be empty")
            }
            var fields = [
                URLQueryItem(name: "usertag_action", value: "add"),
                URLQueryItem(name: "tagname_new", value: trimmedName),
                URLQueryItem(name: "tagcolor_new", value: color ?? ""),
                URLQueryItem(name: "tagweight_new", value: String(min(100, max(-100, weight)))),
                URLQueryItem(name: "usertag_target", value: "0")
            ]
            if watched {
                fields.append(URLQueryItem(name: "tagwatch_new", value: "on"))
            } else if hidden {
                fields.append(URLQueryItem(name: "taghide_new", value: "on"))
            }
            return try await submitMyTags(fields)
        }
    }

    public func deleteMyTag(_ tag: UserTag) async throws -> UserTagList {
        try await mapped {
            guard let id = tag.id else {
                throw GalleryParsingError.serverMessage("Invalid user tag")
            }
            return try await submitMyTags([
                URLQueryItem(name: "usertag_action", value: "mass"),
                URLQueryItem(name: "tagname_new", value: ""),
                URLQueryItem(name: "tagcolor_new", value: ""),
                URLQueryItem(name: "tagweight_new", value: String(tag.tagWeight)),
                URLQueryItem(name: "modify_usertags[]", value: String(id)),
                URLQueryItem(name: "usertag_target", value: "0")
            ])
        }
    }

    public func fetchTorrents(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> [TorrentInfo] {
        try await mapped {
            let site = await client.selectedSite()
            let galleryURL = try SiteRouter.url(for: .gallery(gid: gid, token: token), site: site)
            let response = try await client.execute(
                .torrents(gid: gid, token: token),
                headers: ["Referer": galleryURL.absoluteString],
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try TorrentParser.parse(response.data)
        }
    }

    public func fetchArchiveOptions(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> ArchiveResult {
        try await archivePage(gid: gid, token: token, forceRefresh: forceRefresh) {
            try ArchiveParser.parse($0)
        }
    }

    public func fetchArchiver(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> ArchiverData {
        try await archivePage(gid: gid, token: token, forceRefresh: forceRefresh) {
            try ArchiveParser.parseArchiver($0)
        }
    }

    public func requestHAtHArchive(
        gid: Int64,
        token: String,
        parameterOr: String,
        resolution: String
    ) async throws {
        try await mapped {
            guard !parameterOr.isEmpty, !resolution.isEmpty else {
                throw GalleryParsingError.serverMessage("Invalid archive option")
            }
            let site = await client.selectedSite()
            let route = SiteRouter.snapshot(for: site)
            let galleryURL = try SiteRouter.url(for: .gallery(gid: gid, token: token), site: site)
            let archiveURL = try SiteRouter.url(
                for: .archive(gid: gid, token: token, option: parameterOr),
                site: site
            )
            let response = try await client.execute(mutation(
                url: archiveURL,
                referer: galleryURL,
                origin: route.origin,
                body: formBody([URLQueryItem(name: "hathdl_xres", value: resolution)])
            ))
            if String(data: response.data, encoding: .utf8)?.contains(
                "You must have a H@H client assigned to your account to use this feature."
            ) == true {
                throw AppError.unsupported(.hentaiAtHomeClient)
            }
        }
    }

    public func prepareArchiverDownload(
        gid: Int64,
        token: String,
        actionURL: String,
        type: ArchiverDownloadType
    ) async throws -> String {
        try await mapped {
            let site = await client.selectedSite()
            let route = SiteRouter.snapshot(for: site)
            let galleryURL = try SiteRouter.url(for: .gallery(gid: gid, token: token), site: site)
            guard let action = URL(string: actionURL), action.scheme == "https",
                  action.host?.caseInsensitiveCompare(route.galleryHost) == .orderedSame else {
                throw GalleryParsingError.serverMessage("Invalid archiver URL")
            }
            let start = try await client.execute(mutation(
                url: action,
                referer: galleryURL,
                origin: route.origin,
                body: formBody([
                    URLQueryItem(name: "dltype", value: type.rawValue),
                    URLQueryItem(name: "dlcheck", value: type.submissionTitle)
                ])
            ))
            guard let continuationValue = try ArchiveParser.parseArchiverContinuationURL(start.data),
                  let continuationURL = URL(string: continuationValue, relativeTo: start.url ?? action)?.absoluteURL,
                  continuationURL.scheme == "https" else {
                throw GalleryParsingError.missingRequiredElement("archiver continuation")
            }
            let finalPage = try await client.execute(NetworkRequest(
                url: continuationURL,
                headers: ["Referer": route.origin],
                cachePolicy: .reloadIgnoringLocalCache,
                retryBehavior: .automatic
            ))
            guard let path = try ArchiveParser.parseArchiverDownloadURL(finalPage.data),
                  let downloadURL = URL(string: path, relativeTo: finalPage.url ?? continuationURL)?.absoluteURL,
                  downloadURL.scheme == "https" || downloadURL.scheme == "http" else {
                throw GalleryParsingError.missingRequiredElement("archiver download URL")
            }
            return downloadURL.absoluteString
        }
    }

    private func archivePage<T: Sendable>(
        gid: Int64,
        token: String,
        forceRefresh: Bool,
        parser: (Data) throws -> T
    ) async throws -> T {
        try await mapped {
            let site = await client.selectedSite()
            let galleryURL = try SiteRouter.url(for: .gallery(gid: gid, token: token), site: site)
            let response = try await client.execute(
                .archive(gid: gid, token: token),
                headers: ["Referer": galleryURL.absoluteString],
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try parser(response.data)
        }
    }

    private func submitMyTags(_ fields: [URLQueryItem]) async throws -> UserTagList {
        let site = await client.selectedSite()
        let route = SiteRouter.snapshot(for: site)
        let url = try SiteRouter.url(for: .myTags, site: site)
        let response = try await client.execute(mutation(
            url: url,
            referer: url,
            origin: route.origin,
            body: formBody(fields)
        ))
        return try MyTagListParser.parse(response.data)
    }

    private func apiMutation<T: Sendable>(
        method: String,
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        extra: [String: Any],
        parser: (Data) throws -> T
    ) async throws -> T {
        guard apiUID >= 0, !apiKey.isEmpty else { throw AppError.authentication(.required) }
        return try await mapped {
            let site = await client.selectedSite()
            let route = SiteRouter.snapshot(for: site)
            let apiURL = try SiteRouter.url(for: .api, site: site)
            let galleryURL = try SiteRouter.url(for: .gallery(gid: gid, token: token), site: site)
            var object: [String: Any] = [
                "method": method,
                "apiuid": apiUID,
                "apikey": apiKey,
                "gid": gid,
                "token": token
            ]
            object.merge(extra) { _, new in new }
            let body = try JSONSerialization.data(withJSONObject: object)
            let response = try await client.execute(NetworkRequest(
                url: apiURL,
                method: .post,
                headers: [
                    "Content-Type": "application/json",
                    "Referer": galleryURL.absoluteString,
                    "Origin": route.origin
                ],
                body: body,
                cachePolicy: .reloadIgnoringLocalCache,
                retryBehavior: .never
            ))
            return try parser(response.data)
        }
    }

    private func mutation(url: URL, referer: URL, origin: String, body: Data) -> NetworkRequest {
        NetworkRequest(
            url: url,
            method: .post,
            headers: [
                "Content-Type": "application/x-www-form-urlencoded",
                "Referer": referer.absoluteString,
                "Origin": origin
            ],
            body: body,
            cachePolicy: .reloadIgnoringLocalCache,
            retryBehavior: .never
        )
    }

    private func formBody(_ items: [URLQueryItem]) -> Data {
        var components = URLComponents()
        components.queryItems = items
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    private func mapped<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
            if error == .authenticationRequired {
                throw AppError.authentication(.required)
            }
            throw AppError.remoteProtocolChanged
        } catch is SiteRouteError {
            throw AppError.remoteProtocolChanged
        } catch {
            throw AppError.network(.badResponse)
        }
    }
}
