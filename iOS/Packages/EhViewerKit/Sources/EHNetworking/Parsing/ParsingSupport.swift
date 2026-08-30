import Domain
import Foundation

public enum GalleryParsingError: Error, Sendable, Equatable {
    case invalidEncoding
    case invalidJSON
    case missingRequiredElement(String)
    case invalidGalleryURL
    case authenticationRequired
    case offensiveContentWarning
    case galleryUnavailable
    case serverMessage(String)
}

enum ParsingSupport {
    static func firstMatch(
        _ pattern: String,
        in value: String,
        options: NSRegularExpression.Options = []
    ) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = expression.firstMatch(in: value, range: range) else {
            return nil
        }
        return (0..<match.numberOfRanges).map { index in
            let matchRange = match.range(at: index)
            guard matchRange.location != NSNotFound,
                  let range = Range(matchRange, in: value) else {
                return ""
            }
            return String(value[range])
        }
    }

    static func integer(_ value: String) -> Int {
        Int(value.replacingOccurrences(of: ",", with: "")) ?? 0
    }

    static func integer64(_ value: String) -> Int64 {
        Int64(value.replacingOccurrences(of: ",", with: "")) ?? 0
    }

    static func category(_ value: String) -> Int {
        switch value.lowercased() {
        case "misc": 0x1
        case "doujinshi": 0x2
        case "manga": 0x4
        case "artistcg", "artist cg sets", "artist cg": 0x8
        case "gamecg", "game cg sets", "game cg": 0x10
        case "imageset", "image sets", "image set": 0x20
        case "cosplay": 0x40
        case "asianporn", "asian porn": 0x80
        case "non-h": 0x100
        case "western": 0x200
        default: 0x400
        }
    }

    static func language(title: String, tags: [String]) -> String? {
        let tagMappings: [(String, String)] = [
            ("language:english", "EN"), ("language:chinese", "ZH"),
            ("language:spanish", "ES"), ("language:korean", "KO"),
            ("language:russian", "RU"), ("language:french", "FR"),
            ("language:portuguese", "PT"), ("language:thai", "TH"),
            ("language:german", "DE"), ("language:italian", "IT"),
            ("language:vietnamese", "VI"), ("language:polish", "PL"),
            ("language:hungarian", "HU"), ("language:dutch", "NL")
        ]
        for (tag, language) in tagMappings where tags.contains(tag) {
            return language
        }

        let patterns: [(String, String)] = [
            (#"[(\[]eng(?:lish)?[)\]]|英訳"#, "EN"),
            (#"[(（\[]ch(?:inese)?[)）\]]|[汉漢]化|中[国國][语語]|中文|中国翻訳"#, "ZH"),
            (#"[(\[](?:spanish|Español)[)\]]|スペイン翻訳"#, "ES"),
            (#"[(\[]korean?[)\]]|韓国翻訳"#, "KO"),
            (#"[(\[]rus(?:sian)?[)\]]|ロシア翻訳"#, "RU"),
            (#"[(\[]fr(?:ench)?[)\]]|フランス翻訳"#, "FR"),
            (#"[(\[]portuguese[)\]]|ポルトガル翻訳"#, "PT"),
            (#"[(\[]thai(?: ภาษาไทย)?[)\]]|แปลไทย|タイ翻訳"#, "TH"),
            (#"[(\[]german[)\]]|ドイツ翻訳"#, "DE"),
            (#"[(\[]italiano?[)\]]|イタリア翻訳"#, "IT"),
            (#"[(\[]vietnamese(?: Tiếng Việt)?[)\]]|ベトナム翻訳"#, "VI"),
            (#"[(\[]polish[)\]]|ポーランド翻訳"#, "PL"),
            (#"[(\[]hun(?:garian)?[)\]]|ハンガリー翻訳"#, "HU"),
            (#"[(\[]dutch[)\]]|オランダ翻訳"#, "NL")
        ]
        for (pattern, language) in patterns where firstMatch(
            pattern,
            in: title,
            options: .caseInsensitive
        ) != nil {
            return language
        }
        return nil
    }
}
