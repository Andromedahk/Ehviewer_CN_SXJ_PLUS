import Domain
import Foundation

public struct EHGalleryDetailRepository: GalleryDetailRepository, Sendable {
    private let client: EhAPIClient

    public init(client: EhAPIClient) {
        self.client = client
    }

    public func fetchGalleryDetail(
        gid: Int64,
        token: String,
        forceRefresh: Bool
    ) async throws -> GalleryDetail {
        do {
            let response = try await client.execute(
                .gallery(gid: gid, token: token),
                cachePolicy: forceRefresh ? .reloadIgnoringLocalCache : .useProtocolPolicy
            )
            return try GalleryDetailParser.parse(response.data)
        } catch let error as AppError {
            throw error
        } catch let error as GalleryParsingError {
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
            return try RateGalleryParser.parse(response.data)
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
