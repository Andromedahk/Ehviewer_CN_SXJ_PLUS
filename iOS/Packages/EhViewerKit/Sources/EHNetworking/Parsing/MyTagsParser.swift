import Domain
import Foundation

public enum MyTagListParser {
    public static func parse(_ data: Data) throws -> UserTagList {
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

        if let message = document.root.firstElement(where: { $0.hasClass("d") })?
            .firstElement(named: "p")?.text.nonEmpty {
            throw GalleryParsingError.serverMessage(message)
        }
        guard let container = document.root.firstElement(withID: "usertags_outer") else {
            return UserTagList()
        }

        let tags = container.elementChildren.compactMap(parseTag)
        return UserTagList(userTags: tags)
    }

    private static func parseTag(_ element: HTMLNode) -> UserTag? {
        guard let userTagID = element.attribute("id"),
              userTagID.hasPrefix("usertag_"),
              let numericID = userTagID.dropFirst("usertag_".count).nonEmpty,
              numericID != "0" else {
            return nil
        }

        let preview = element.firstElement(withID: "tagpreview_\(numericID)")
        let watch = element.firstElement(withID: "tagwatch_\(numericID)")
        let hide = element.firstElement(withID: "taghide_\(numericID)")
        let colorInput = element.firstElement(withID: "tagcolor_\(numericID)")
        let weightInput = element.firstElement(withID: "tagweight_\(numericID)")
        let color = colorInput?.attribute("value")?.nonEmpty
            ?? colorInput?.attribute("placeholder")?.nonEmpty
        let weight = weightInput?.attribute("value").flatMap(Int.init)
            ?? weightInput?.attribute("placeholder").flatMap(Int.init)
            ?? 0

        return UserTag(
            userTagId: userTagID,
            tagName: preview?.attribute("title")?.nonEmpty,
            watched: watch?.attribute("checked") != nil,
            hidden: hide?.attribute("checked") != nil,
            color: color,
            tagWeight: weight
        )
    }
}

/// Source-compatible spelling retained for Android call-site migrations.
public typealias MyTagLitParser = MyTagListParser

private extension Substring {
    var nonEmpty: String? { isEmpty ? nil : String(self) }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
