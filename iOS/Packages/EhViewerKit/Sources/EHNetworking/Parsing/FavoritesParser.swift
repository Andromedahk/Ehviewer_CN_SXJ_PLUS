import Domain
import Foundation

public enum FavoritesParser {
    public static func parse(_ data: Data) throws -> FavoritesResult {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        if source.contains("This page requires you to log on.</p>") {
            throw GalleryParsingError.authenticationRequired
        }
        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }

        let favoriteNodes = document.root.elements(withClass: "fp")
        guard favoriteNodes.count == 11 else {
            throw GalleryParsingError.missingRequiredElement("favorite categories")
        }
        let categories = try favoriteNodes.prefix(10).enumerated().map { slot, node in
            let children = node.elementChildren
            guard children.count >= 3 else {
                throw GalleryParsingError.missingRequiredElement("favorite category")
            }
            return FavoriteCategorySummary(
                slot: slot,
                name: children[2].text,
                count: ParsingSupport.integer(children[0].text)
            )
        }

        let order = document.root.firstElement(withClass: "searchnav")?
            .firstElement(named: "select")?
            .firstElement { $0.tagName == "option" && $0.attribute("selected") != nil }?
            .attribute("value")
        let list = try GalleryListParser.parse(document: document, source: source)
        return FavoritesResult(categories: categories, order: order, list: list)
    }
}
