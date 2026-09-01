import Domain
import Foundation

public struct EHGalleryTagMetadataRepository: GalleryTagMetadataRepository, Sendable {
    private let client: EhAPIClient

    public init(client: EhAPIClient) {
        self.client = client
    }

    public func fetchGalleryTagMetadata(
        _ requests: [GalleryTagMetadataRequest]
    ) async throws -> [GalleryTagMetadataResult] {
        guard !requests.isEmpty else { return [] }
        guard requests.count <= 25 else { throw AppError.remoteProtocolChanged }
        do {
            let site = await client.selectedSite()
            let route = SiteRouter.snapshot(for: site)
            let apiURL = try SiteRouter.url(for: .api, site: site)
            let body = try JSONSerialization.data(withJSONObject: [
                "method": "gdata",
                "gidlist": requests.map { [$0.gid, $0.token] },
                "namespace": 1
            ])
            let response = try await client.execute(NetworkRequest(
                url: apiURL,
                method: .post,
                headers: [
                    "Content-Type": "application/json",
                    "Referer": route.referer,
                    "Origin": route.origin
                ],
                body: body,
                cachePolicy: .reloadIgnoringLocalCache,
                retryBehavior: .idempotent
            ))
            return try Self.parse(response.data, requests: requests)
        } catch let error as AppError {
            throw error
        } catch is SiteRouteError {
            throw AppError.remoteProtocolChanged
        } catch {
            throw AppError.network(.badResponse)
        }
    }

    static func parse(
        _ data: Data,
        requests: [GalleryTagMetadataRequest]
    ) throws -> [GalleryTagMetadataResult] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let metadata = root["gmetadata"] as? [[String: Any]] else {
            throw AppError.remoteProtocolChanged
        }
        var results: [Int64: GalleryTagMetadataResult] = [:]
        for object in metadata {
            let gid: Int64?
            if let number = object["gid"] as? NSNumber {
                gid = number.int64Value
            } else if let value = object["gid"] as? String {
                gid = Int64(value)
            } else {
                gid = nil
            }
            guard let gid else { continue }
            if let error = object["error"] as? String, !error.isEmpty {
                results[gid] = GalleryTagMetadataResult(gid: gid, errorMessage: error)
            } else {
                let tags = (object["tags"] as? [Any])?.compactMap { $0 as? String } ?? []
                results[gid] = GalleryTagMetadataResult(gid: gid, tags: tags)
            }
        }
        return requests.map { request in
            results[request.gid] ?? GalleryTagMetadataResult(
                gid: request.gid,
                errorMessage: "No metadata returned for this gallery"
            )
        }
    }
}
