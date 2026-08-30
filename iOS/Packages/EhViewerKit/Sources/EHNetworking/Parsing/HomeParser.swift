import Domain
import Foundation

public enum HomeParser {
    public static func parse(_ data: Data) throws -> HomeDetail {
        let document: HTMLDocument
        do {
            document = try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
        let boxes = document.root.elements(withClass: "homebox")
        guard !boxes.isEmpty else {
            return HomeDetail()
        }

        var detail = HomeDetail()
        let quotaText = boxes[0].text
        if let values = ParsingSupport.firstMatch(
            #"currently at\s+([\d,]+)\s+towards (?:your account limit of|a limit of)\s+([\d,]+)"#,
            in: quotaText,
            options: .caseInsensitive
        ), values.count >= 3 {
            detail.used = ParsingSupport.integer64(values[1])
            detail.total = ParsingSupport.integer64(values[2])
        }
        if let values = ParsingSupport.firstMatch(
            #"(?:spending|Reset Cost:)\s+([\d,]+)\s+GP"#,
            in: quotaText,
            options: .caseInsensitive
        ), values.count >= 2 {
            detail.resetCost = ParsingSupport.integer64(values[1])
        }

        if boxes.count > 2 {
            let gains = boxes[2].text
            detail.fromGalleryVisits = amount(before: "GP from gallery visits", in: gains)
            detail.fromTorrentCompletions = amount(before: "GP from torrent completions", in: gains)
            detail.fromArchiveDownloads = amount(before: "GP from archive downloads", in: gains)
            detail.fromHentaiAtHome = amount(before: "GP from Hentai@Home", in: gains)
        }
        if boxes.count > 4,
           let values = ParsingSupport.firstMatch(
               #"Current Moderation Power\s*([\d,]+)"#,
               in: boxes[4].text,
               options: .caseInsensitive
           ), values.count >= 2 {
            detail.currentModerationPower = ParsingSupport.integer64(values[1])
        }
        return detail
    }

    private static func amount(before label: String, in value: String) -> Int64 {
        let escapedLabel = NSRegularExpression.escapedPattern(for: label)
        guard let values = ParsingSupport.firstMatch(
            #"([\d,]+)\s+"# + escapedLabel,
            in: value,
            options: .caseInsensitive
        ), values.count >= 2 else {
            return 0
        }
        return ParsingSupport.integer64(values[1])
    }
}
