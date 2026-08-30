import Domain
import Foundation

public enum TorrentParser {
    public static func parse(_ data: Data) throws -> [TorrentInfo] {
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

        return document.root.elements(named: "form").compactMap { form in
            guard let link = form.elements(named: "a").first(where: {
                $0.attribute("href")?.contains(".torrent") == true
            }), var url = link.attribute("href") else {
                return nil
            }
            if let privateParameter = url.range(of: "?p=") {
                url = String(url[..<privateParameter.lowerBound])
            }
            let posted = form.elements(named: "span").first(where: {
                $0.text == "Posted:"
            })?.nextElementSibling?.text ?? ""
            return TorrentInfo(url: url, name: link.text, posted: posted)
        }
    }
}
