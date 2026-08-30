import Foundation

/// Persisted page-token metadata stored in the legacy `.ehviewer` file.
public struct SpiderInfo: Codable, Equatable, Hashable, Sendable {
    public static let currentVersion = 2
    public static let tokenFailed = "failed"

    public var version: Int
    public var startPage: Int
    public var gid: Int64
    public var token: String?
    public var pages: Int
    public var previewPages: Int
    public var previewPerPage: Int
    public var pageTokens: [Int: String]

    public var pTokenMap: [Int: String] {
        get { pageTokens }
        set { pageTokens = newValue }
    }

    public init(gid: Int64 = -1, token: String? = nil) {
        self.version = Self.currentVersion
        self.startPage = 0
        self.gid = gid
        self.token = token
        self.pages = -1
        self.previewPages = -1
        self.previewPerPage = -1
        self.pageTokens = [:]
    }

    public init(serialized: String) throws {
        let lines = serialized.split(whereSeparator: { $0.isNewline }).map(String.init)
        guard !lines.isEmpty else {
            throw DomainModelError.invalidSpiderInfo(.missingHeader)
        }

        let parsedVersion: Int
        let payloadStart: Int
        if lines[0] == "VERSION2" {
            parsedVersion = 2
            payloadStart = 1
        } else if lines[0].hasPrefix("VERSION") {
            throw DomainModelError.invalidSpiderInfo(.unsupportedVersion)
        } else {
            // Android version 1 files have no version header; the first line is the start page.
            parsedVersion = 1
            payloadStart = 0
        }

        let minimumLineCount = payloadStart + (parsedVersion == 2 ? 7 : 7)
        guard lines.count >= minimumLineCount else {
            throw DomainModelError.invalidSpiderInfo(.missingHeader)
        }

        guard let startPage = Int(lines[payloadStart], radix: 16), startPage >= 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidStartPage)
        }
        guard let gid = Int64(lines[payloadStart + 1]), gid >= 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidGalleryID)
        }
        let token = lines[payloadStart + 2]
        guard !token.isEmpty else {
            throw DomainModelError.invalidSpiderInfo(.missingToken)
        }
        guard let previewPages = Int(lines[payloadStart + 4]), previewPages >= 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidPreviewPages)
        }

        let previewPerPage: Int
        let pageCountLine: String
        if parsedVersion == 2 {
            guard let value = Int(lines[payloadStart + 5]), value >= 0 else {
                throw DomainModelError.invalidSpiderInfo(.invalidPreviewPerPage)
            }
            previewPerPage = value
            pageCountLine = lines[payloadStart + 6]
        } else {
            previewPerPage = -1
            // Version 1 has a legacy preview-per-page line which the Android reader ignores.
            pageCountLine = lines[payloadStart + 6]
        }

        guard let pages = Int(pageCountLine), pages > 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidPageCount)
        }

        var pageTokens: [Int: String] = [:]
        let firstEntryIndex = payloadStart + 7
        for line in lines.dropFirst(firstEntryIndex) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, let index = Int(parts[0]), index >= 0, !parts[1].isEmpty else {
                throw DomainModelError.invalidSpiderInfo(.invalidPageEntry)
            }
            guard pageTokens[index] == nil else {
                throw DomainModelError.invalidSpiderInfo(.duplicatePageEntry)
            }
            pageTokens[index] = parts[1]
        }

        self.version = parsedVersion
        self.startPage = startPage
        self.gid = gid
        self.token = token
        self.pages = pages
        self.previewPages = previewPages
        self.previewPerPage = previewPerPage
        self.pageTokens = pageTokens
    }

    /// Writes the current canonical version. Failed/empty page tokens are intentionally omitted,
    /// matching the Android writer.
    public func serialized() throws -> String {
        guard gid >= 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidGalleryID)
        }
        guard let token, !token.isEmpty else {
            throw DomainModelError.invalidSpiderInfo(.missingToken)
        }
        guard pages > 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidPageCount)
        }
        guard previewPages >= 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidPreviewPages)
        }
        guard previewPerPage >= 0 else {
            throw DomainModelError.invalidSpiderInfo(.invalidPreviewPerPage)
        }

        var lines = [
            "VERSION2",
            String(format: "%08x", max(startPage, 0)),
            String(gid),
            token,
            "1",
            String(previewPages),
            String(previewPerPage),
            String(pages)
        ]
        for index in pageTokens.keys.sorted() {
            guard let pageToken = pageTokens[index], !pageToken.isEmpty else { continue }
            if pageToken == Self.tokenFailed { continue }
            lines.append("\(index) \(pageToken)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
