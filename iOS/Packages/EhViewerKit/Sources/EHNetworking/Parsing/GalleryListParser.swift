import Domain
import Foundation

public enum GalleryListParser {
    public static func parse(_ data: Data) throws -> GalleryListResult {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
        return try parse(document: document, source: source)
    }

    static func parse(document: HTMLDocument, source: String) throws -> GalleryListResult {
        var result = parsePagination(document.root)
        result.hasNoWatchedTags = source.contains("You do not have any watched tags")
        if source.contains("No hits found</p>") {
            result.pages = 0
            result.galleries = []
            return result
        }

        guard let listElement = document.root.firstElement(withClass: "itg") else {
            throw GalleryParsingError.missingRequiredElement("itg")
        }
        let galleryNodes = listElement.elements(withClass: "glname")
        result.galleries = try galleryNodes.map(parseGallery)
        if result.galleries.isEmpty, listElement.text.isEmpty {
            throw GalleryParsingError.missingRequiredElement("gallery")
        }
        return result
    }

    private static func parsePagination(_ root: HTMLNode) -> GalleryListResult {
        var result = GalleryListResult()
        if let pagination = root.firstElement(withClass: "ptt") {
            let cells = pagination.elements(named: "td")
            if cells.count >= 2 {
                result.pages = ParsingSupport.integer(cells[cells.count - 2].text)
            }
            if let lastCell = cells.last,
               let href = lastCell.firstElement(named: "a")?.attribute("href") {
                result.nextPage = pageNumber(from: href) ?? 0
            }
            return result
        }

        if let navigation = root.firstElement(withClass: "searchnav") {
            result.pages = -1
            result.nextPage = -1
            result.firstHref = navigation.firstElement {
                $0.attribute("id")?.caseInsensitiveCompare("uFirst") == .orderedSame
            }?.attribute("href")
            result.previousHref = navigation.firstElement {
                $0.attribute("id")?.caseInsensitiveCompare("uprev") == .orderedSame
            }?.attribute("href")
            result.nextHref = navigation.firstElement {
                $0.attribute("id")?.caseInsensitiveCompare("unext") == .orderedSame
            }?.attribute("href")
            result.lastHref = navigation.firstElement {
                $0.attribute("id")?.caseInsensitiveCompare("ulast") == .orderedSame
            }?.attribute("href")
            if let searchText = root.firstElement(withClass: "searchtext")?.text {
                result.resultCount = resultCount(from: searchText)
            }
            return result
        }

        result.pages = 1
        return result
    }

    private static func parseGallery(_ nameNode: HTMLNode) throws -> Gallery {
        let container = galleryContainer(for: nameNode)
        let galleryLink = nameNode.firstElement(named: "a")
            ?? (nameNode.parent?.tagName == "a" ? nameNode.parent : nil)
            ?? container.firstElement {
                $0.tagName == "a" && ($0.attribute("href")?.contains("/g/") == true)
            }
        guard let href = galleryLink?.attribute("href"),
              let urlParts = ParsingSupport.firstMatch(#"/g/(\d+)/([A-Za-z0-9]+)/?"#, in: href),
              urlParts.count >= 3,
              let gid = Int64(urlParts[1]) else {
            throw GalleryParsingError.invalidGalleryURL
        }

        let title = nameNode.firstElement(withClass: "glink")?.text ?? nameNode.text
        guard !title.isEmpty else {
            throw GalleryParsingError.missingRequiredElement("gallery title")
        }
        var gallery = Gallery(gid: gid)
        gallery.token = urlParts[2]
        gallery.title = title

        if let categoryNode = container.firstElement(where: {
            $0.hasClass("cn") || $0.hasClass("cs")
        }) {
            gallery.category = ParsingSupport.category(categoryNode.text)
        } else {
            gallery.category = 0x400
        }

        if let image = firstThumbnail(in: container) {
            gallery.thumb = image.attribute("data-src").flatMap(nonEmptyHTTPURL)
                ?? image.attribute("src").flatMap(nonEmptyHTTPURL)
            if let size = ParsingSupport.firstMatch(
                #"height:\s*(\d+)px;\s*width:\s*(\d+)px"#,
                in: image.attribute("style") ?? "",
                options: .caseInsensitive
            ), size.count >= 3 {
                gallery.thumbHeight = ParsingSupport.integer(size[1])
                gallery.thumbWidth = ParsingSupport.integer(size[2])
            }
        }

        if let posted = container.firstElement(where: {
            $0.attribute("id") == "posted_\(gid)"
        }) {
            gallery.posted = posted.text
            gallery.favoriteSlot = favoriteSlot(from: posted.attribute("style") ?? "")
        }

        if let ratingNode = container.firstElement(withClass: "ir") {
            gallery.rating = rating(from: ratingNode.attribute("style") ?? "") ?? -1
            gallery.rated = ratingNode.hasClass("irr")
                || ratingNode.hasClass("irg")
                || ratingNode.hasClass("irb")
        }

        gallery.uploader = container.firstElement {
            $0.tagName == "a" && ($0.attribute("href")?.contains("/uploader/") == true)
        }?.text.nilIfEmpty

        if let pages = ParsingSupport.firstMatch(#"(\d+)\s+pages?"#, in: container.text),
           pages.count >= 2 {
            gallery.pages = ParsingSupport.integer(pages[1])
        }

        let tags = container.elements(where: { $0.hasClass("gt") || $0.hasClass("gtl") })
            .compactMap { $0.attribute("title")?.nilIfEmpty }
        gallery.tgList = tags.isEmpty ? nil : tags
        gallery.simpleLanguage = ParsingSupport.language(title: title, tags: tags)
        return gallery
    }

    private static func galleryContainer(for node: HTMLNode) -> HTMLNode {
        node.firstAncestor {
            $0.tagName == "tr" || $0.hasClass("gl1t") || $0.hasClass("gl2e")
        } ?? node.parent ?? node
    }

    private static func firstThumbnail(in container: HTMLNode) -> HTMLNode? {
        container.elements(named: "img").first { image in
            image.attribute("data-src").flatMap(nonEmptyHTTPURL) != nil
                || image.attribute("src").flatMap(nonEmptyHTTPURL) != nil
        }
    }

    private static func nonEmptyHTTPURL(_ value: String) -> String? {
        let lowercased = value.lowercased()
        return lowercased.hasPrefix("https://") || lowercased.hasPrefix("http://") ? value : nil
    }

    private static func favoriteSlot(from style: String) -> Int {
        guard let values = ParsingSupport.firstMatch(
            #"background-color:\s*rgba\((\d+),(\d+),(\d+),"#,
            in: style,
            options: .caseInsensitive
        ), values.count >= 4 else {
            return Gallery.favoriteSlotNotSet
        }
        let colors = [
            [0, 0, 0], [240, 0, 0], [240, 160, 0], [208, 208, 0], [0, 128, 0],
            [144, 240, 64], [64, 176, 240], [0, 0, 240], [80, 0, 128], [224, 128, 224]
        ]
        let candidate = values[1...3].map(ParsingSupport.integer)
        return colors.firstIndex(of: candidate) ?? Gallery.favoriteSlotNotSet
    }

    private static func rating(from style: String) -> Double? {
        guard let expression = try? NSRegularExpression(pattern: #"\d+px"#) else { return nil }
        let range = NSRange(style.startIndex..<style.endIndex, in: style)
        let matches = expression.matches(in: style, range: range)
        guard matches.count >= 2,
              let firstRange = Range(matches[0].range, in: style),
              let secondRange = Range(matches[1].range, in: style) else {
            return nil
        }
        let first = ParsingSupport.integer(String(style[firstRange]).replacingOccurrences(of: "px", with: ""))
        let second = ParsingSupport.integer(String(style[secondRange]).replacingOccurrences(of: "px", with: ""))
        var value = 5 - first / 16
        if second == 21 {
            value -= 1
            return Double(value) + 0.5
        }
        return Double(value)
    }

    private static func pageNumber(from href: String) -> Int? {
        for pattern in [#"[?&]page=(\d+)"#, #"[?&]next=(\d+)"#] {
            if let values = ParsingSupport.firstMatch(pattern, in: href), values.count >= 2 {
                return Int(values[1])
            }
        }
        return nil
    }

    private static func resultCount(from value: String) -> String? {
        guard let values = ParsingSupport.firstMatch(
            #"Found\s+(.+?)\s+results"#,
            in: value,
            options: .caseInsensitive
        ), values.count >= 2 else {
            return nil
        }
        let count = values[1].trimmingCharacters(in: .whitespacesAndNewlines)
        if count.caseInsensitiveCompare("thousands of") == .orderedSame
            || count.caseInsensitiveCompare("thousands") == .orderedSame {
            return "1,000+"
        }
        if count.lowercased().hasPrefix("about ") {
            return String(count.dropFirst("about ".count)) + "+"
        }
        return count.replacingOccurrences(of: " ", with: "")
    }
}

public enum PopularGalleriesParser {
    public static func parse(_ data: Data) throws -> GalleryListResult {
        try GalleryListParser.parse(data)
    }
}

public enum WatchedGalleriesParser {
    public static func parse(_ data: Data) throws -> GalleryListResult {
        try GalleryListParser.parse(data)
    }
}

public typealias SubscriptionGalleriesParser = WatchedGalleriesParser

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
