import Domain
import Foundation

public enum GalleryDetailParser {
    private static let offensiveMessage =
        "And if you choose to ignore this warning, you lose all rights to complain about it in the future."
    private static let piningMessage = "This gallery is pining for the fjords."

    public static func parse(_ data: Data) throws -> GalleryDetail {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        if source.contains(offensiveMessage) {
            throw GalleryParsingError.offensiveContentWarning
        }
        if source.contains(piningMessage) || source.contains("This gallery is unavailable") {
            throw GalleryParsingError.galleryUnavailable
        }

        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
        if let message = document.root.firstElement(where: { $0.hasClass("d") })?
            .firstElement(named: "p")?.text.nonEmpty {
            throw GalleryParsingError.serverMessage(message)
        }

        guard let gidMatch = ParsingSupport.firstMatch(
            #"var\s+gid\s*=\s*(-?\d+)\s*;"#,
            in: source
        ), gidMatch.count >= 2,
        let gid = Int64(gidMatch[1]), gid >= 0,
        let token = capture(#"var\s+token\s*=\s*\"([A-Za-z0-9]+)\"\s*;"#, in: source),
        let apiUIDText = capture(#"var\s+apiuid\s*=\s*(-?\d+)\s*;"#, in: source),
        let apiUID = Int64(apiUIDText),
        let apiKey = capture(#"var\s+apikey\s*=\s*\"([A-Za-z0-9]+)\"\s*;"#, in: source) else {
            throw GalleryParsingError.missingRequiredElement("gallery detail identity")
        }

        guard let galleryRoot = document.root.firstElement(withID: "gm")
            ?? document.root.firstElement(withClass: "gm") else {
            throw GalleryParsingError.missingRequiredElement("gallery detail")
        }

        var detail = GalleryDetail(gallery: Gallery(gid: gid))
        detail.token = token
        detail.apiUid = apiUID
        detail.apiKey = apiKey
        detail.title = galleryRoot.firstElement(withID: "gn")?.text.nonEmpty
        detail.titleJpn = galleryRoot.firstElement(withID: "gj")?.text.nonEmpty
        detail.uploader = galleryRoot.firstElement(withID: "gdn")?.text.nonEmpty

        if let category = galleryRoot.firstElement(withID: "gdc")?.firstElement(where: {
            $0.hasClass("cn") || $0.hasClass("cs")
        }) {
            detail.category = ParsingSupport.category(category.text)
        } else {
            detail.category = 0x400
        }

        if let coverStyle = galleryRoot.firstElement(withID: "gd1")?
            .firstElement(where: { $0.attribute("style")?.contains("url(") == true })?
            .attribute("style"),
           let coverURL = capture(#"url\(([^)]+)\)"#, in: coverStyle) {
            detail.thumb = coverURL.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        }

        parseDetailRows(into: &detail, root: galleryRoot)
        parseRating(into: &detail, root: galleryRoot)
        parseFavorite(into: &detail, root: galleryRoot)
        parseDownloadLinks(into: &detail, root: galleryRoot)
        detail.tags = parseTagGroups(document.root)
        detail.comments = parseComments(document.root)

        let preview = try GalleryPreviewParser.parse(document: document)
        detail.previewPages = preview.pages
        detail.previewSet = preview.previews
        detail.spiderInfoPages = detail.pages
        detail.spiderInfoPreviewPages = preview.pages
        detail.spiderInfoPreviewSet = preview.previews
        detail.newVersions = parseNewVersions(document.root)
        return detail
    }

    private static func parseDetailRows(into detail: inout GalleryDetail, root: HTMLNode) {
        guard let table = root.firstElement(withID: "gdd")?.firstElement(named: "table") else {
            return
        }
        for row in table.elements(named: "tr") {
            let cells = row.elementChildren.filter { $0.tagName == "td" }
            guard cells.count >= 2 else { continue }
            let key = cells[0].text
            let value = cells[1].text
            switch key {
            case let key where key.hasPrefix("Posted"):
                detail.posted = value.nonEmpty
            case let key where key.hasPrefix("Parent"):
                detail.parent = cells[1].firstElement(named: "a")?.attribute("href")
            case let key where key.hasPrefix("Visible"):
                detail.visible = value.nonEmpty
            case let key where key.hasPrefix("Language"):
                detail.language = value.nonEmpty
            case let key where key.hasPrefix("File Size"):
                detail.size = value.nonEmpty
            case let key where key.hasPrefix("Length"):
                detail.pages = capture(#"([\d,]+)\s+pages?"#, in: value)
                    .map(ParsingSupport.integer) ?? 1
            case let key where key.hasPrefix("Favorited"):
                if value == "Never" {
                    detail.favoriteCount = 0
                } else if value == "Once" {
                    detail.favoriteCount = 1
                } else {
                    detail.favoriteCount = capture(#"([\d,]+)"#, in: value)
                        .map(ParsingSupport.integer) ?? 0
                }
            default:
                continue
            }
        }
    }

    private static func parseRating(into detail: inout GalleryDetail, root: HTMLNode) {
        detail.ratingCount = root.firstElement(withID: "rating_count")
            .map { ParsingSupport.integer($0.text) } ?? 0
        guard let label = root.firstElement(withID: "rating_label")?.text else {
            detail.rating = -1
            return
        }
        if label == "Not Yet Rated" {
            detail.rating = -1
        } else {
            detail.rating = capture(#"(-?\d+(?:\.\d+)?)$"#, in: label)
                .flatMap(Double.init) ?? 0
        }
    }

    private static func parseFavorite(into detail: inout GalleryDetail, root: HTMLNode) {
        guard let favorite = root.firstElement(withID: "gdf") else { return }
        let name = favorite.text
        detail.isFavorited = name != "Add to Favorites"
        detail.favoriteName = detail.isFavorited ? name.nonEmpty : nil
        if let slot = capture(#"Favorites\s+(\d+)"#, in: name).flatMap(Int.init) {
            detail.favoriteSlot = slot
        }
    }

    private static func parseDownloadLinks(into detail: inout GalleryDetail, root: HTMLNode) {
        for link in root.elements(named: "a") {
            let text = link.text
            let popup = capture(#"popUp\('([^']+)'"#, in: link.attribute("onclick") ?? "")
            if text.hasPrefix("Torrent Download") {
                detail.torrentUrl = popup
                detail.torrentCount = capture(#"\(([\d,]+)\)"#, in: text)
                    .map(ParsingSupport.integer) ?? 0
            } else if text.hasPrefix("Archive Download") {
                detail.archiveUrl = popup
            }
        }
    }

    private static func parseTagGroups(_ root: HTMLNode) -> [GalleryTagGroup] {
        guard let table = root.firstElement(withID: "taglist")?.firstElement(named: "table") else {
            return []
        }
        return table.elements(named: "tr").compactMap { row in
            let cells = row.elementChildren.filter { $0.tagName == "td" }
            guard cells.count >= 2 else { return nil }
            let namespace = cells[0].text.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            let tags = cells[1].elements(named: "a").compactMap { link -> String? in
                let tag = link.text.components(separatedBy: "|").first?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return tag?.nonEmpty
            }
            guard !namespace.isEmpty, !tags.isEmpty else { return nil }
            return GalleryTagGroup(groupName: namespace, tags: tags)
        }
    }

    static func parseComments(_ root: HTMLNode) -> CommentList {
        guard let commentsRoot = root.firstElement(withID: "cdiv") else {
            return CommentList()
        }
        let comments = commentsRoot.elements(withClass: "c1").compactMap(parseComment)
        let hasMore = commentsRoot.firstElement(withID: "chd")?.text
            .localizedCaseInsensitiveContains("click to show all") == true
        return CommentList(comments: comments, hasMore: hasMore)
    }

    private static func parseComment(_ node: HTMLNode) -> Comment? {
        guard let header = node.firstElement(withClass: "c3"),
              let content = node.firstElement(withClass: "c6") else {
            return nil
        }
        let contentID = content.attribute("id") ?? ""
        let anchorName = node.previousElementSibling?.attribute("name") ?? ""
        let identifier = capture(#"(?:comment_|c)(\d+)"#, in: contentID)
            ?? capture(#"c(\d+)"#, in: anchorName)
            ?? "0"
        var comment = Comment(id: Int64(identifier) ?? 0)

        if let controls = node.firstElement(withClass: "c4") {
            for link in controls.elements(named: "a") {
                switch link.text {
                case "Vote+":
                    comment.voteUpAble = true
                    comment.voteUpEd = link.attribute("style")?.isEmpty == false
                case "Vote-":
                    comment.voteDownAble = true
                    comment.voteDownEd = link.attribute("style")?.isEmpty == false
                case "Edit":
                    comment.editable = true
                default:
                    continue
                }
            }
        }
        comment.voteState = node.firstElement(withClass: "c7")?.text.nonEmpty
        if let score = node.firstElement(withClass: "c5")?.firstElement(named: "span")?.text {
            comment.score = Int(score) ?? 0
        }
        if let dateText = capture(
            #"Posted on\s+(.+?)(?:\s+by:|$)"#,
            in: header.text,
            options: .caseInsensitive
        ) {
            comment.time = milliseconds(fromWebDate: dateText)
        }
        comment.user = header.elements(named: "a").first(where: { !$0.text.isEmpty })?.text
        comment.comment = content.innerHTML.nonEmpty
        if let edited = node.firstElement(withClass: "c8")?.firstElement(named: "strong")?.text {
            comment.lastEdited = milliseconds(fromWebDate: edited)
        }
        return comment
    }

    private static func parseNewVersions(_ root: HTMLNode) -> [NewVersion]? {
        guard let versionsRoot = root.firstElement(withID: "gnd") else { return nil }
        let versions = versionsRoot.elements(named: "a").compactMap { link -> NewVersion? in
            guard let url = link.attribute("href"), url.contains("/g/") else { return nil }
            var suffix = ""
            if let parent = link.parent,
               let index = parent.children.firstIndex(where: { $0 === link }) {
                for sibling in parent.children.dropFirst(index + 1) {
                    if sibling.tagName == "br" || sibling.tagName == "a" { break }
                    switch sibling.kind {
                    case let .text(value): suffix += value
                    default: suffix += sibling.text
                    }
                }
            }
            let name = (link.text + suffix).normalizedWhitespace
            return NewVersion(versionUrl: url, versionName: name)
        }
        return versions.isEmpty ? nil : versions
    }

    private static func milliseconds(fromWebDate value: String) -> Int64 {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "dd MMMM yyyy, HH:mm"
        guard let date = formatter.date(from: value) else { return 0 }
        return Int64(date.timeIntervalSince1970 * 1_000)
    }

    private static func capture(
        _ pattern: String,
        in value: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let match = ParsingSupport.firstMatch(pattern, in: value, options: options),
              match.count >= 2 else {
            return nil
        }
        return match[1]
    }
}

public enum GalleryPreviewParser {
    public static func parse(_ data: Data) throws -> GalleryPreviewResult {
        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
        return try parse(document: document)
    }

    static func parse(document: HTMLDocument) throws -> GalleryPreviewResult {
        guard let previewRoot = document.root.firstElement(withID: "gdt") else {
            throw GalleryParsingError.missingRequiredElement("gallery previews")
        }
        let previews = previewRoot.elements(named: "a").compactMap(parsePreview)
        guard !previews.isEmpty else {
            throw GalleryParsingError.missingRequiredElement("gallery preview item")
        }
        return GalleryPreviewResult(pages: previewPageCount(document.root), previews: previews)
    }

    private static func previewPageCount(_ root: HTMLNode) -> Int {
        guard let pagination = root.firstElement(withClass: "ptt") else { return 1 }
        let cells = pagination.elements(named: "td")
        guard cells.count >= 2 else { return 1 }
        return max(ParsingSupport.integer(cells[cells.count - 2].text), 1)
    }

    private static func parsePreview(_ link: HTMLNode) -> GalleryPreview? {
        guard let pageURL = link.attribute("href"), pageURL.contains("/s/") else { return nil }
        let descriptor = link.firstElement(where: {
            $0.attribute("title")?.hasPrefix("Page ") == true
        })
        let positionText = descriptor?.attribute("title").flatMap {
            capture(#"Page\s+([\d,]+)"#, in: $0)
        } ?? link.firstElement(named: "img")?.attribute("alt")
        guard let positionText else { return nil }
        let position = ParsingSupport.integer(positionText) - 1
        guard position >= 0 else { return nil }

        let styleNodes = [descriptor, link.parent] + link.elements(where: {
            $0.attribute("style")?.contains("url(") == true
        }).map(Optional.some)
        let style = styleNodes.compactMap { $0?.attribute("style") }
            .first(where: { $0.contains("url(") })

        var preview = GalleryPreview(position: position)
        preview.pageUrl = pageURL
        if let style,
           let rawImageURL = capture(#"url\(([^)]+)\)"#, in: style),
           let imageURL = rawImageURL
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            .nonEmpty {
            preview.imageUrl = imageURL
            preview.imageKey = imageKey(from: imageURL)
            preview.clipWidth = capture(#"width:\s*(\d+)px"#, in: style)
                .map(ParsingSupport.integer) ?? GalleryPreview.unsetClipValue
            preview.clipHeight = capture(#"height:\s*(\d+)px"#, in: style)
                .map(ParsingSupport.integer) ?? GalleryPreview.unsetClipValue
            if let offsets = ParsingSupport.firstMatch(
                #"\)\s*(-?\d+)(?:px)?\s+(-?\d+)(?:px)?"#,
                in: style
            ), offsets.count >= 3 {
                preview.offsetX = abs(ParsingSupport.integer(offsets[1]))
                preview.offsetY = abs(ParsingSupport.integer(offsets[2]))
            } else {
                preview.offsetX = 0
                preview.offsetY = 0
            }
            return preview
        }

        guard let imageURL = link.firstElement(named: "img")?.attribute("src")?.nonEmpty else {
            return nil
        }
        preview.imageUrl = imageURL
        preview.imageKey = imageKey(from: imageURL)
        return preview
    }

    private static func imageKey(from imageURL: String) -> String {
        guard let slash = imageURL.firstIndex(of: "/") else { return imageURL }
        return String(imageURL[imageURL.index(after: slash)...])
    }

    private static func capture(_ pattern: String, in value: String) -> String? {
        guard let match = ParsingSupport.firstMatch(pattern, in: value), match.count >= 2 else {
            return nil
        }
        return match[1]
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
    var normalizedWhitespace: String {
        split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
