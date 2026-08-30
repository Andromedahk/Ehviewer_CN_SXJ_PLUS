import Domain
import Foundation
import ReaderCore

/// A normalized event received from the operating system or another app.
public enum ExternalEntryRoute: Equatable, Sendable {
    case gallery(gid: Int64, token: String, page: Int?)
    case list(GalleryListQuery)
    case search(SearchQuery)
    case imageFile(URL)
    case archiveFile(URL)
    case invalid(String)
}

/// Converts all external entry formats into one typed route before SwiftUI navigation starts.
public enum ExternalEntryRouter {
    public static let supportedHosts: Set<String> = [
        "e-hentai.org",
        "exhentai.org",
        "lofi.e-hentai.org",
        "www.e-hentai.org",
        "www.exhentai.org"
    ]

    public static func route(for url: URL) -> ExternalEntryRoute {
        if url.isFileURL {
            if ArchiveReader.format(for: url) != nil {
                return .archiveFile(url)
            }
            return .invalid("这个文件不是受支持的压缩包（ZIP、CBZ、RAR、CBR 或 7z）。")
        }

        switch url.scheme?.lowercased() {
        case "ehviewer":
            return routeForEhViewerURL(url)
        case "http", "https":
            return routeForWebURL(url)
        default:
            return .invalid("无法识别这个链接。")
        }
    }

    public static func route(forSharedText text: String) -> ExternalEntryRoute {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return .invalid("分享内容为空。") }

        if let url = extractURL(from: normalized), isSupportedWebURL(url) {
            return route(for: url)
        }
        return .search(SearchQuery(keyword: normalized))
    }

    public static func routeFromClipboard() -> ExternalEntryRoute {
        guard let text = ClipboardLinkAction.readText() else {
            return .invalid("剪贴板中没有可读取的文本。")
        }
        guard let url = extractURL(from: text) else {
            return .invalid("剪贴板中没有 E-Hentai 或 ExHentai 链接。")
        }
        return route(for: url)
    }

    public static func normalize(_ text: String) -> String {
        text
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func extractURL(from text: String) -> URL? {
        for component in text.split(whereSeparator: { $0.isWhitespace }) {
            let candidate = component
                .trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'.,;()[]{}。！？"))
            guard let url = URL(string: candidate), isSupportedWebURL(url) else { continue }
            return url
        }
        return nil
    }

    private static func routeForWebURL(_ url: URL) -> ExternalEntryRoute {
        guard isSupportedWebURL(url) else {
            return .invalid("仅支持 E-Hentai 和 ExHentai 链接。")
        }

        let parts = pathComponents(of: url)
        if parts.count >= 3,
           ["g", "mpv"].contains(parts[0].lowercased()),
           let gid = Int64(parts[1]), gid >= 0,
           isGalleryToken(parts[2]) {
            return .gallery(gid: gid, token: parts[2].lowercased(), page: nil)
        }
        if parts.count >= 3,
           parts[0].caseInsensitiveCompare("s") == .orderedSame,
           isGalleryToken(parts[1]) {
            let pageParts = parts[2].split(separator: "-", maxSplits: 1)
            if pageParts.count == 2,
               let gid = Int64(pageParts[0]), gid >= 0,
               let oneBasedPage = Int(pageParts[1]), oneBasedPage > 0 {
                return .gallery(
                    gid: gid,
                    token: parts[1].lowercased(),
                    page: oneBasedPage - 1
                )
            }
        }
        if parts.count >= 2, parts[0].caseInsensitiveCompare("uploader") == .orderedSame {
            return .list(.init(source: .uploader(decoded(parts[1]))))
        }
        if parts.count >= 2, parts[0].caseInsensitiveCompare("tag") == .orderedSame {
            return .list(.init(source: .tag(decoded(parts[1]))))
        }
        if parts.first?.caseInsensitiveCompare("popular") == .orderedSame {
            return .list(.init(source: .popular))
        }
        if let keyword = queryValue(named: "f_search", in: url), !keyword.isEmpty {
            let keyword = keyword.replacingOccurrences(of: "+", with: " ")
            return .search(SearchQuery(keyword: keyword))
        }
        return .list(.init(source: .home))
    }

    private static func routeForEhViewerURL(_ url: URL) -> ExternalEntryRoute {
        let parts = pathComponents(of: url)
        let action = (url.host ?? parts.first ?? "").lowercased()
        let pathParts = url.host == nil ? Array(parts.dropFirst()) : parts

        switch action {
        case "gallery":
            let values = pathParts
            guard values.count >= 2,
                  let gid = Int64(values[0]), gid >= 0,
                  isGalleryToken(values[1]) else {
                return .invalid("图库链接缺少有效的 GID 或 Token。")
            }
            return .gallery(gid: gid, token: values[1].lowercased(), page: nil)
        case "search":
            guard let keyword = queryValue(named: "keyword", in: url), !keyword.isEmpty else {
                return .invalid("搜索链接缺少关键词。")
            }
            return .search(SearchQuery(keyword: keyword))
        case "share":
            if let path = queryValue(named: "path", in: url), !path.isEmpty {
                return .imageFile(URL(fileURLWithPath: path))
            }
            if let text = queryValue(named: "text", in: url) ?? queryValue(named: "value", in: url) {
                return route(forSharedText: text)
            }
            return .invalid("分享内容为空。")
        default:
            return .invalid("无法识别这个 EhViewer 链接。")
        }
    }

    private static func isSupportedWebURL(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host?.lowercased() else { return false }
        return supportedHosts.contains(host)
    }

    private static func pathComponents(of url: URL) -> [String] {
        url.pathComponents
            .filter { $0 != "/" && !$0.isEmpty }
            .map(decoded(_:))
    }

    private static func decoded(_ value: String) -> String {
        value.removingPercentEncoding ?? value
    }

    private static func queryValue(named name: String, in url: URL) -> String? {
        guard let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }), let value = item.value else { return nil }
        return (value.removingPercentEncoding ?? value)
            .replacingOccurrences(of: "+", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isGalleryToken(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) || ($0 >= 65 && $0 <= 70)
        }
    }
}
