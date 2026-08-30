import Domain
import Foundation

public enum TopListParser {
    private static let offensiveMessage =
        "And if you choose to ignore this warning, you lose all rights to complain about it in the future."
    private static let unavailableMessage = "This gallery is pining for the fjords."

    public static func parse(_ data: Data) throws -> TopListDetail {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        if source.contains(offensiveMessage) {
            throw GalleryParsingError.offensiveContentWarning
        }
        if source.contains(unavailableMessage) {
            throw GalleryParsingError.galleryUnavailable
        }
        if let message = ParsingSupport.firstMatch(
            #"<div class=\"d\">\s*<p>([^<]+)</p>"#,
            in: source,
            options: .caseInsensitive
        ), message.count >= 2 {
            throw GalleryParsingError.serverMessage(message[1])
        }

        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
        guard let container = document.root.firstElement(withClass: "ido") else {
            throw GalleryParsingError.missingRequiredElement("top list")
        }
        let title = container.elementChildren.first?.text ?? ""
        let sections = container.elementChildren.filter {
            $0.firstElement(named: "h2") != nil && !$0.elements(withClass: "tun").isEmpty
        }
        let types = TopListType.allCases
        guard sections.count >= types.count else {
            throw GalleryParsingError.missingRequiredElement("top list sections")
        }

        let lists = try zip(types, sections).map { type, section in
            let periods = section.elements(withClass: "tdo")
            guard periods.count >= 4 else {
                throw GalleryParsingError.missingRequiredElement("top list periods")
            }
            return TopListInfo(
                type: type,
                allTime: parseItems(periods[0]),
                pastYear: parseItems(periods[1]),
                pastMonth: parseItems(periods[2]),
                yesterday: parseItems(periods[3])
            )
        }
        return TopListDetail(title: title, lists: lists)
    }

    private static func parseItems(_ period: HTMLNode) -> [TopListItem] {
        period.elements(withClass: "tun").compactMap { node in
            guard let link = node.firstElement(named: "a"),
                  let href = link.attribute("href"),
                  !link.text.isEmpty else {
                return nil
            }
            return TopListItem(value: link.text, href: href)
        }
    }
}
