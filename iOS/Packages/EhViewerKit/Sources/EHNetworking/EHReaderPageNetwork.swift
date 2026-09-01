import Domain
import Foundation

/// Android-compatible page-token, show-key and image download adapter for ReaderCore.
public struct EHReaderPageNetwork: ReaderPageNetwork, Sendable {
    private let client: EhAPIClient
    private let timeoutSeconds: Int?
    private let diagnostics: any DiagnosticLogSink

    public init(
        client: EhAPIClient,
        timeoutSeconds: Int? = 30,
        diagnostics: any DiagnosticLogSink = NoopDiagnosticLogSink()
    ) {
        self.client = client
        self.timeoutSeconds = timeoutSeconds
        self.diagnostics = diagnostics
    }

    public func fetchTokenPage(
        gallery: Gallery,
        previewPage: Int
    ) async throws -> ReaderTokenPage {
        guard let galleryToken = gallery.token, !galleryToken.isEmpty, previewPage >= 0 else {
            throw AppError.remoteProtocolChanged
        }
        var response: NetworkResponse?
        do {
            response = try await client.execute(
                .gallery(gid: gallery.gid, token: galleryToken, page: previewPage),
                cachePolicy: .reloadIgnoringLocalCache
            )
            let detail = try GalleryDetailParser.parse(response!.data)
            let previews = detail.spiderInfoPreviewSet.isEmpty
                ? detail.previewSet
                : detail.spiderInfoPreviewSet
            var tokens: [Int: String] = [:]
            for preview in previews {
                guard let pageURL = preview.pageUrl,
                      let result = GalleryPageURLParser.parse(pageURL),
                      result.gid == gallery.gid else {
                    continue
                }
                tokens[result.page] = result.pageToken
            }
            guard detail.pageCount > 0, !tokens.isEmpty else {
                throw AppError.remoteProtocolChanged
            }

            let previewPerPage: Int
            if previewPage == 0 {
                previewPerPage = max(1, previews.count)
            } else if let firstPosition = previews.map(\.position).min(), firstPosition > 0 {
                previewPerPage = max(1, firstPosition / previewPage)
            } else {
                previewPerPage = max(1, previews.count)
            }
            return ReaderTokenPage(
                pageCount: detail.pageCount,
                previewPageCount: max(1, detail.spiderInfoPreviewPages),
                previewPerPage: previewPerPage,
                pageTokens: tokens
            )
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
            recordParseFailure(error, operation: "reader-token-page", response: response)
            throw map(error)
        } catch is SiteRouteError {
            throw AppError.remoteProtocolChanged
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    public func resolvePage(
        gallery: Gallery,
        index: Int,
        pageToken: String,
        previousPageToken: String?,
        showKey: String?,
        forceHTML: Bool,
        prefersOriginal: Bool
    ) async throws -> ReaderResolvedPage {
        var response: NetworkResponse?
        do {
            let site = await client.selectedSite()
            let pageURL = try SiteRouter.url(
                for: .galleryPage(gid: gallery.gid, pageToken: pageToken, pageIndex: index),
                site: site
            )
            let result: ImagePageAPIResult
            let refreshedShowKey: String?

            if showKey == nil || forceHTML {
                response = try await client.execute(NetworkRequest(
                    url: pageURL,
                    headers: ["Referer": SiteRouter.snapshot(for: site).referer],
                    cachePolicy: .reloadIgnoringLocalCache,
                    timeoutSeconds: timeoutSeconds
                ))
                let htmlResult = try GalleryPageParser.parse(response!.data)
                result = ImagePageAPIResult(
                    imageUrl: htmlResult.imageUrl,
                    skipHathKey: htmlResult.skipHathKey,
                    originImageUrl: htmlResult.originImageUrl
                )
                refreshedShowKey = htmlResult.showKey
            } else {
                guard let showKey else { throw ReaderPageNetworkError.keyMismatch }
                let apiURL = try SiteRouter.url(for: .api, site: site)
                var headers = [
                    "Content-Type": "application/json",
                    "Origin": SiteRouter.snapshot(for: site).origin
                ]
                if index > 0, let previousPageToken {
                    headers["Referer"] = try SiteRouter.url(
                        for: .galleryPage(
                            gid: gallery.gid,
                            pageToken: previousPageToken,
                            pageIndex: index - 1
                        ),
                        site: site
                    ).absoluteString
                }
                let body = try JSONSerialization.data(withJSONObject: [
                    "method": "showpage",
                    "gid": gallery.gid,
                    "page": index + 1,
                    "imgkey": pageToken,
                    "showkey": showKey
                ])
                response = try await client.execute(NetworkRequest(
                    url: apiURL,
                    method: .post,
                    headers: headers,
                    body: body,
                    cachePolicy: .reloadIgnoringLocalCache,
                    timeoutSeconds: timeoutSeconds,
                    retryBehavior: .idempotent
                ))
                result = try GalleryPageAPIParser.parse(response!.data)
                refreshedShowKey = nil
            }

            var selectedURL = result.imageUrl
            var permitsRedirect = false
            if prefersOriginal, let originalURL = result.originImageUrl, !originalURL.isEmpty {
                selectedURL = Self.appendingSkipKey(result.skipHathKey, to: originalURL)
                permitsRedirect = true
            } else if selectedURL.isEmpty, let otherURL = result.otherImageUrl {
                selectedURL = otherURL
            }
            guard let target = URL(string: selectedURL),
                  let scheme = target.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  target.user == nil,
                  target.password == nil else {
                throw ReaderPageNetworkError.invalidImageURL
            }
            if target.path.hasSuffix("/509.gif") || target.path.hasSuffix("/509s.gif") {
                throw ReaderPageNetworkError.imageQuotaExceeded
            }
            return ReaderResolvedPage(
                imageURL: target.absoluteString,
                refererURL: pageURL.absoluteString,
                showKey: refreshedShowKey,
                permitsRedirect: permitsRedirect
            )
        } catch let error as ReaderPageNetworkError {
            throw error
        } catch let error as GalleryParsingError {
            recordParseFailure(error, operation: "reader-page", response: response)
            if case let .serverMessage(message) = error,
               message.caseInsensitiveCompare("Key mismatch") == .orderedSame {
                throw ReaderPageNetworkError.keyMismatch
            }
            throw map(error)
        } catch let error as AppError {
            throw error
        } catch is SiteRouteError {
            throw AppError.remoteProtocolChanged
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    public func downloadPage(
        _ page: ReaderResolvedPage,
        progress: @escaping @Sendable (ReaderDownloadProgress) async -> Void
    ) async throws -> ReaderPagePayload {
        guard let imageURL = URL(string: page.imageURL),
              let refererURL = URL(string: page.refererURL) else {
            throw ReaderPageNetworkError.invalidImageURL
        }
        do {
            let response = try await client.executeStreaming(NetworkRequest(
                url: imageURL,
                headers: ["Referer": refererURL.absoluteString],
                cachePolicy: .reloadIgnoringLocalCache,
                timeoutSeconds: timeoutSeconds,
                retryBehavior: .automatic
            )) { received, total in
                await progress(ReaderDownloadProgress(receivedBytes: received, totalBytes: total))
            }
            if !page.permitsRedirect,
               let responseURL = response.url,
               responseURL.absoluteString != imageURL.absoluteString {
                throw ReaderPageNetworkError.redirectedUnexpectedly
            }
            let contentType = response.headers.first {
                $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame
            }?.value.components(separatedBy: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fileExtension = Self.fileExtension(
                contentType: contentType,
                fallbackURL: response.url ?? imageURL
            )
            return ReaderPagePayload(
                data: response.data,
                contentType: contentType,
                fileExtension: fileExtension
            )
        } catch let error as ReaderPageNetworkError {
            throw error
        } catch let error as AppError {
            throw error
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    private static func appendingSkipKey(_ key: String?, to value: String) -> String {
        guard let key, !key.isEmpty,
              var components = URLComponents(string: value) else {
            return value
        }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "nl" }
        items.append(URLQueryItem(name: "nl", value: key))
        components.queryItems = items
        return components.url?.absoluteString ?? value
    }

    private static func fileExtension(contentType: String?, fallbackURL: URL) -> String {
        switch contentType?.lowercased() {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/heic", "image/heif": return "heic"
        case "image/avif": return "avif"
        default:
            let value = fallbackURL.pathExtension.lowercased()
            return ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"]
                .contains(value) ? value : "jpg"
        }
    }

    private func map(_ error: GalleryParsingError) -> AppError {
        switch error {
        case .authenticationRequired:
            .authentication(.required)
        case .offensiveContentWarning, .galleryUnavailable, .serverMessage,
             .invalidEncoding, .invalidJSON, .missingRequiredElement, .invalidGalleryURL:
            .remoteProtocolChanged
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
