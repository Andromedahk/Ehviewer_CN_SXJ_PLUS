import Domain
import Foundation

public struct EHGalleryDetailRepository: GalleryDetailRepository, Sendable {
    private let client: EhAPIClient
    private let diagnostics: any DiagnosticLogSink

    public init(client: EhAPIClient, diagnostics: any DiagnosticLogSink = NoopDiagnosticLogSink()) {
        self.client = client
        self.diagnostics = diagnostics
    }

    public func fetchGalleryDetail(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> GalleryDetail {
        var response: NetworkResponse?
        do {
            response = try await client.execute(
                .gallery(gid: gid, token: token),
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try GalleryDetailParser.parse(response!.data)
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
            recordParseFailure(error, operation: "gallery-detail", response: response)
            switch error {
            case .authenticationRequired:
                throw AppError.authentication(.required)
            case .offensiveContentWarning, .galleryUnavailable, .serverMessage,
                 .invalidEncoding, .invalidJSON, .missingRequiredElement, .invalidGalleryURL:
                throw AppError.remoteProtocolChanged
            }
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    public func rateGallery(
        gid: Int64,
        token: String,
        apiUID: Int64,
        apiKey: String,
        rating: Double
    ) async throws -> GalleryRating {
        guard apiUID >= 0, !apiKey.isEmpty else {
            throw AppError.authentication(.required)
        }

        var response: NetworkResponse?
        do {
            let site = await client.selectedSite()
            let apiURL = try SiteRouter.url(for: .api, site: site)
            let galleryURL = try SiteRouter.url(
                for: .gallery(gid: gid, token: token),
                site: site
            )
            let route = SiteRouter.snapshot(for: site)
            let ratingUnits = min(10, max(1, Int(ceil(rating * 2))))
            let body = try JSONSerialization.data(withJSONObject: [
                "method": "rategallery",
                "apiuid": apiUID,
                "apikey": apiKey,
                "gid": gid,
                "token": token,
                "rating": ratingUnits
            ])
            response = try await client.execute(NetworkRequest(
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
            return try RateGalleryParser.parse(response!.data)
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
            diagnostics.recordParseFailure(
                operation: "gallery-rate",
                requestURL: response?.url,
                statusCode: response?.statusCode,
                responseHeaders: response?.headers ?? [:],
                responseBody: response?.data,
                errorDescription: String(describing: error)
            )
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
