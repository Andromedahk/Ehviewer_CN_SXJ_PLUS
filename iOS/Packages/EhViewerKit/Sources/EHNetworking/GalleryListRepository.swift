import Domain
import Foundation

public enum GalleryListURLBuilderError: Error, Equatable, Sendable {
    case invalidPage
    case invalidDate
    case invalidCursor
    case unsupportedCursorHost
    case emptyPathComponent
}

/// Builds the same list URLs as Android's `ListUrlBuilder`, including its category bit semantics.
public enum GalleryListURLBuilder {
    public static func url(
        for query: GalleryListQuery,
        page: GalleryListPage,
        site: GallerySite
    ) throws -> URL {
        switch page {
        case let .cursor(value):
            return try cursorURL(value, site: site)
        case let .dateJump(baseCursor, target):
            let base = try cursorURL(baseCursor, site: site)
            return try applying(target, to: base)
        case .initial, .number:
            return try regularURL(for: query, page: page, site: site)
        }
    }

    private static func regularURL(
        for query: GalleryListQuery,
        page: GalleryListPage,
        site: GallerySite
    ) throws -> URL {
        let pageNumber: Int
        switch page {
        case .initial:
            pageNumber = 0
        case let .number(value):
            guard value >= 0 else { throw GalleryListURLBuilderError.invalidPage }
            pageNumber = value
        case .cursor, .dateJump:
            throw GalleryListURLBuilderError.invalidPage
        }

        let endpoint: SiteEndpoint
        switch query.source {
        case .home, .search, .uploader, .tag:
            endpoint = .root
        case .subscriptions:
            endpoint = .watched
        case .popular:
            endpoint = .popular
        case .topList:
            endpoint = .topList
        case .imageSearch:
            endpoint = .imageSearch
        }
        let baseURL = try SiteRouter.url(for: endpoint, site: site)
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw GalleryListURLBuilderError.invalidCursor
        }
        var items: [URLQueryItem] = []

        switch query.source {
        case .home, .subscriptions:
            appendCategoryFilter(query, to: &items)
            if case .subscriptions = query.source {
                appendSearchParameters(query, keyword: query.searchKeyword, to: &items)
            }
            if pageNumber > 0 {
                items.append(URLQueryItem(name: "page", value: String(pageNumber)))
            }
        case let .search(keyword):
            guard !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GalleryListURLBuilderError.emptyPathComponent
            }
            appendCategoryFilter(query, to: &items)
            appendSearchParameters(query, keyword: keyword, to: &items)
            if pageNumber > 0 {
                items.append(URLQueryItem(name: "page", value: String(pageNumber)))
            }
        case let .uploader(name):
            components.percentEncodedPath = try encodedPath(prefix: "uploader", value: name)
            if pageNumber > 0 {
                components.percentEncodedPath += "/\(pageNumber)"
            }
        case let .tag(tag):
            components.percentEncodedPath = try encodedPath(prefix: "tag", value: tag)
            if pageNumber > 0 {
                components.percentEncodedPath += "/\(pageNumber)"
            }
        case .popular:
            guard pageNumber == 0 else { throw GalleryListURLBuilderError.invalidPage }
        case let .topList(range):
            guard pageNumber < 200 else { throw GalleryListURLBuilderError.invalidPage }
            items.append(URLQueryItem(name: "tl", value: range.rawValue))
            if pageNumber > 0 {
                items.append(URLQueryItem(name: "p", value: String(pageNumber)))
            }
        case .imageSearch:
            guard pageNumber == 0 else { throw GalleryListURLBuilderError.invalidPage }
        }

        if !items.isEmpty {
            components.queryItems = (components.queryItems ?? []) + items
        }
        guard let url = components.url else {
            throw GalleryListURLBuilderError.invalidCursor
        }
        return url
    }

    private static func appendCategoryFilter(
        _ query: GalleryListQuery,
        to items: inout [URLQueryItem]
    ) {
        let included = query.includedCategoryMask & GalleryCategory.allMask
        if included != GalleryCategory.allMask {
            items.append(URLQueryItem(name: "f_cats", value: String(included)))
        }
    }

    private static func appendSearchParameters(
        _ query: GalleryListQuery,
        keyword: String?,
        to items: inout [URLQueryItem]
    ) {
        if let keyword, !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "f_search", value: keyword))
        }
        guard let options = query.searchOptions else { return }

        items.append(URLQueryItem(name: "advsearch", value: "1"))
        if let advanced = options.advanced {
            let flags: [(Int, String)] = [
                (SearchAdvancedOptions.searchGalleryTitleBit, "f_sname"),
                (SearchAdvancedOptions.searchGalleryTagsBit, "f_stags"),
                (SearchAdvancedOptions.searchGalleryDescriptionBit, "f_sdesc"),
                (SearchAdvancedOptions.searchTorrentFilenamesBit, "f_storr"),
                (SearchAdvancedOptions.onlyShowGalleriesWithTorrentsBit, "f_sto"),
                (SearchAdvancedOptions.searchLowWeightTagsBit, "f_sdt1"),
                (SearchAdvancedOptions.searchDownvotedTagsBit, "f_sdt2"),
                (SearchAdvancedOptions.searchExpungedGalleriesBit, "f_sh"),
                (SearchAdvancedOptions.disableDefaultFilterLanguageBit, "f_sfl"),
                (SearchAdvancedOptions.disableDefaultFilterUploaderBit, "f_sfu"),
                (SearchAdvancedOptions.disableDefaultFilterTagsBit, "f_sft")
            ]
            for (bit, name) in flags where advanced.rawValue & bit != 0 {
                items.append(URLQueryItem(name: name, value: "on"))
            }
        }
        if let minimumRating = options.minimumRating {
            items.append(URLQueryItem(name: "f_sr", value: "on"))
            items.append(URLQueryItem(name: "f_srdd", value: String(minimumRating)))
        }
        if options.pageFrom != nil || options.pageTo != nil {
            items.append(URLQueryItem(name: "f_sp", value: "on"))
            items.append(URLQueryItem(name: "f_spf", value: options.pageFrom.map(String.init) ?? ""))
            items.append(URLQueryItem(name: "f_spt", value: options.pageTo.map(String.init) ?? ""))
        }
    }

    private static func encodedPath(prefix: String, value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw GalleryListURLBuilderError.emptyPathComponent }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%?#")
        guard let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw GalleryListURLBuilderError.emptyPathComponent
        }
        return "/\(prefix)/\(encoded)"
    }

    private static func cursorURL(_ value: String, site: GallerySite) throws -> URL {
        let root = try SiteRouter.url(for: .root, site: site)
        guard let candidate = URL(string: value, relativeTo: root)?.absoluteURL,
              let scheme = candidate.scheme?.lowercased(), scheme == "https",
              candidate.user == nil, candidate.password == nil,
              candidate.port == nil else {
            throw GalleryListURLBuilderError.invalidCursor
        }
        let selectedHost = SiteRouter.snapshot(for: site).galleryHost.lowercased()
        let allowedHosts = [selectedHost, "e-hentai.org"]
        guard let host = candidate.host?.lowercased(), allowedHosts.contains(host) else {
            throw GalleryListURLBuilderError.unsupportedCursorHost
        }
        return candidate
    }

    private static func applying(_ target: GalleryDateJump, to url: URL) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw GalleryListURLBuilderError.invalidCursor
        }
        var items = (components.queryItems ?? []).filter {
            $0.name.caseInsensitiveCompare("seek") != .orderedSame
                && $0.name.caseInsensitiveCompare("jump") != .orderedSame
        }
        switch target {
        case let .relative(relative):
            items.append(URLQueryItem(name: "jump", value: relative.rawValue))
        case let .date(value):
            guard isValid(value) else { throw GalleryListURLBuilderError.invalidDate }
            items.append(URLQueryItem(
                name: "seek",
                value: "\(value.year)-\(value.month)-\(value.day)"
            ))
        }
        components.queryItems = items
        guard let result = components.url else {
            throw GalleryListURLBuilderError.invalidCursor
        }
        return result
    }

    private static func isValid(_ value: GalleryCalendarDate) -> Bool {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = value.year
        components.month = value.month
        components.day = value.day
        guard let date = components.date else { return false }
        let resolved = components.calendar?.dateComponents([.year, .month, .day], from: date)
        return resolved?.year == value.year
            && resolved?.month == value.month
            && resolved?.day == value.day
    }
}

public struct EHGalleryListRepository: GalleryListRepository, Sendable {
    private let client: EhAPIClient
    private let diagnostics: any DiagnosticLogSink

    public init(client: EhAPIClient, diagnostics: any DiagnosticLogSink = NoopDiagnosticLogSink()) {
        self.client = client
        self.diagnostics = diagnostics
    }

    public func fetchGalleries(
        query: GalleryListQuery,
        page: GalleryListPage,
        forceRefresh: Bool
    ) async throws -> GalleryListResult {
        var response: NetworkResponse?
        do {
            if query.source == .imageSearch, page == .initial {
                throw AppError.remoteProtocolChanged
            }
            let site = await client.selectedSite()
            let url = try GalleryListURLBuilder.url(for: query, page: page, site: site)
            response = try await client.execute(NetworkRequest(
                url: url,
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            ))
            switch query.source {
            case .popular:
                return try PopularGalleriesParser.parse(response!.data)
            case .subscriptions:
                return try WatchedGalleriesParser.parse(response!.data)
            case .home, .topList, .uploader, .tag, .search:
                return try GalleryListParser.parse(response!.data)
            case .imageSearch:
                return try GalleryListParser.parse(response!.data)
            }
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
            recordParseFailure(error, operation: "gallery-list", response: response)
            switch error {
            case .authenticationRequired:
                throw AppError.authentication(.required)
            case .offensiveContentWarning, .galleryUnavailable, .serverMessage,
                 .invalidEncoding, .invalidJSON, .missingRequiredElement, .invalidGalleryURL:
                throw AppError.remoteProtocolChanged
            }
        } catch is GalleryListURLBuilderError {
            throw AppError.remoteProtocolChanged
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    public func searchGalleriesByImage(
        _ request: GalleryImageSearchRequest
    ) async throws -> GalleryListResult {
        var response: NetworkResponse?
        do {
            let site = await client.selectedSite()
            let networkRequest = try GalleryImageSearchRequestBuilder.networkRequest(
                for: request,
                site: site
            )
            response = try await client.execute(networkRequest)
            return try GalleryListParser.parse(response!.data)
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
            recordParseFailure(error, operation: "gallery-image-search", response: response)
            if error == .authenticationRequired {
                throw AppError.authentication(.required)
            }
            throw AppError.remoteProtocolChanged
        } catch is GalleryImageSearchRequestBuilderError {
            throw AppError.remoteProtocolChanged
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    public func fetchTopLists(forceRefresh: Bool) async throws -> TopListDetail {
        var response: NetworkResponse?
        do {
            response = try await client.execute(
                .topList,
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try TopListParser.parse(response!.data)
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
            recordParseFailure(error, operation: "top-lists", response: response)
            throw AppError.remoteProtocolChanged
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    private func recordParseFailure(
        _ error: GalleryParsingError,
        operation: String,
        response: NetworkResponse?
    ) {
        diagnostics.recordParseFailure(
            operation: operation,
            requestURL: response?.url,
            statusCode: response?.statusCode,
            responseHeaders: response?.headers ?? [:],
            responseBody: response?.data,
            errorDescription: String(describing: error)
        )
    }
}
