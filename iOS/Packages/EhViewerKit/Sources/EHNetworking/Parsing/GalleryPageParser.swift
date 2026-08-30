import Domain
import Foundation

public enum GalleryPageParser {
    public static func parse(_ data: Data) throws -> ImagePageResult {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }

        guard let imageURL = imageURL(in: document.root),
              let showKey = capture(#"var\s+showkey\s*=\s*\"([0-9a-z]+)\"\s*;"#, in: source) else {
            throw GalleryParsingError.missingRequiredElement("image URL or show key")
        }
        return ImagePageResult(
            imageUrl: imageURL,
            skipHathKey: skipHathKey(in: document.root),
            originImageUrl: originImageURL(in: document.root),
            showKey: showKey
        )
    }
}

public enum GalleryPageAPIParser {
    public static func parse(_ data: Data) throws -> ImagePageAPIResult {
        let object: [String: Any]
        do {
            guard let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw GalleryParsingError.invalidJSON
            }
            object = decoded
        } catch let error as GalleryParsingError {
            throw error
        } catch {
            throw GalleryParsingError.invalidJSON
        }

        if let error = object["error"] as? String {
            throw GalleryParsingError.serverMessage(error)
        }
        guard let imageFragment = object["i3"] as? String,
              let controlsFragment = object["i6"] as? String else {
            throw GalleryParsingError.missingRequiredElement("image API fields")
        }
        let imageDocument = try fragmentDocument(imageFragment)
        let controlsDocument = try fragmentDocument(controlsFragment)
        guard let imageURL = imageURL(in: imageDocument.root) else {
            throw GalleryParsingError.missingRequiredElement("image API URL")
        }

        let originFragment = object["i7"] as? String
        let originDocument = try originFragment.map(fragmentDocument)
        let originURL = originDocument.flatMap { originImageURL(in: $0.root) }
            ?? originImageURL(in: controlsDocument.root)
        let otherURL = controlsDocument.root.elements(named: "a").compactMap { link in
            capture(
                #"prompt\('Copy the URL below\.',\s*'([^']+)'"#,
                in: link.attribute("onclick") ?? ""
            )
        }.first

        return ImagePageAPIResult(
            imageUrl: imageURL,
            otherImageUrl: otherURL,
            skipHathKey: skipHathKey(in: controlsDocument.root),
            originImageUrl: originURL
        )
    }
}

public enum GalleryTokenAPIParser {
    public static func parse(_ data: Data) throws -> String {
        let object: [String: Any]
        do {
            guard let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw GalleryParsingError.invalidJSON
            }
            object = decoded
        } catch let error as GalleryParsingError {
            throw error
        } catch {
            throw GalleryParsingError.invalidJSON
        }
        guard let entries = object["tokenlist"] as? [[String: Any]],
              let first = entries.first else {
            throw GalleryParsingError.missingRequiredElement("token list")
        }
        if let token = first["token"] as? String, !token.isEmpty {
            return token
        }
        if let error = first["error"] as? String {
            throw GalleryParsingError.serverMessage(error)
        }
        throw GalleryParsingError.missingRequiredElement("gallery token")
    }
}

public typealias GalleryPageApiParser = GalleryPageAPIParser
public typealias GalleryTokenApiParser = GalleryTokenAPIParser

private func fragmentDocument(_ value: String) throws -> HTMLDocument {
    guard let data = value.data(using: .utf8) else {
        throw GalleryParsingError.invalidEncoding
    }
    do {
        return try HTMLDocument(data: data)
    } catch {
        throw GalleryParsingError.invalidEncoding
    }
}

private func imageURL(in root: HTMLNode) -> String? {
    root.firstElement {
        $0.tagName == "img" && (
            $0.attribute("id")?.caseInsensitiveCompare("img") == .orderedSame
                || $0.attribute("style") != nil
        )
    }?.attribute("src")
}

private func skipHathKey(in root: HTMLNode) -> String? {
    root.elements(where: { $0.attribute("onclick")?.contains("nl(") == true })
        .compactMap { capture(#"nl\(['\"]([^'\"\)]+)"#, in: $0.attribute("onclick") ?? "") }
        .first
}

private func originImageURL(in root: HTMLNode) -> String? {
    root.elements(named: "a").compactMap { $0.attribute("href") }
        .first(where: { $0.contains("fullimg") })
}

private func capture(_ pattern: String, in value: String) -> String? {
    guard let match = ParsingSupport.firstMatch(pattern, in: value), match.count >= 2 else {
        return nil
    }
    return match[1]
}
