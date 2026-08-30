import Domain
import Foundation

public enum GalleryImageSearchRequestBuilderError: Error, Equatable, Sendable {
    case emptyImage
    case invalidFileName
}

/// Builds the multipart upload used by Android's `EhEngine.imageSearch`.
public enum GalleryImageSearchRequestBuilder {
    public static func networkRequest(
        for request: GalleryImageSearchRequest,
        site: GallerySite,
        boundary: String = "EhViewerBoundary-\(UUID().uuidString)"
    ) throws -> NetworkRequest {
        guard !request.imageData.isEmpty else {
            throw GalleryImageSearchRequestBuilderError.emptyImage
        }
        let fileName = sanitizedFileName(request.fileName)
        guard !fileName.isEmpty else {
            throw GalleryImageSearchRequestBuilderError.invalidFileName
        }

        let imageURL = try SiteRouter.url(for: .imageSearch, site: site)
        let route = SiteRouter.snapshot(for: site)
        var body = Data()
        appendFile(
            name: "sfile",
            fileName: fileName,
            mimeType: normalizedMIMEType(request.mimeType),
            data: request.imageData,
            boundary: boundary,
            to: &body
        )
        if request.useSimilarityScan {
            appendField(name: "fs_similar", value: "on", boundary: boundary, to: &body)
        }
        if request.onlySearchCovers {
            appendField(name: "fs_covers", value: "on", boundary: boundary, to: &body)
        }
        if request.showExpunged {
            appendField(name: "fs_exp", value: "on", boundary: boundary, to: &body)
        }
        appendField(name: "f_sfile", value: "File Search", boundary: boundary, to: &body)
        body.appendUTF8("--\(boundary)--\r\n")

        return NetworkRequest(
            url: imageURL,
            method: .post,
            headers: [
                "Content-Type": "multipart/form-data; boundary=\(boundary)",
                "Content-Length": String(body.count),
                "Origin": route.origin,
                "Referer": route.referer + "/",
                "Accept": "text/html,application/xhtml+xml"
            ],
            body: body,
            cachePolicy: .reloadIgnoringLocalCache,
            timeoutSeconds: 60,
            retryBehavior: .never,
            redirectPolicy: .follow(maximum: 10)
        )
    }

    private static func appendFile(
        name: String,
        fileName: String,
        mimeType: String,
        data: Data,
        boundary: String,
        to body: inout Data
    ) {
        body.appendUTF8("--\(boundary)\r\n")
        body.appendUTF8(
            "Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"; size=\"40\"\r\n"
        )
        body.appendUTF8("Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        body.appendUTF8("\r\n")
    }

    private static func appendField(
        name: String,
        value: String,
        boundary: String,
        to body: inout Data
    ) {
        body.appendUTF8("--\(boundary)\r\n")
        body.appendUTF8("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        body.appendUTF8(value + "\r\n")
    }

    private static func sanitizedFileName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\r", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
    }

    private static func normalizedMIMEType(_ value: String) -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.hasPrefix("image/"),
              value.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 && $0 != 59 }) else {
            return "application/octet-stream"
        }
        return value
    }
}

private extension Data {
    mutating func appendUTF8(_ value: String) {
        append(contentsOf: value.utf8)
    }
}
