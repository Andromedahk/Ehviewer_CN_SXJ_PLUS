import Domain
import Foundation

public enum SignInParser {
    public static func parse(_ data: Data) throws -> String {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }

        if let match = ParsingSupport.firstMatch(
            #"<p>You are now logged in as: (.+?)<"#,
            in: source,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ), match.count >= 2, !match[1].isEmpty {
            return match[1]
        }

        let errorPatterns = [
            #"<h4>The error returned was:</h4>\s*<p>(.+?)</p>"#,
            #"<span\s+class=[\"']postcolor[\"']>(.+?)</span>"#
        ]
        for pattern in errorPatterns {
            if let match = ParsingSupport.firstMatch(
                pattern,
                in: source,
                options: [.caseInsensitive, .dotMatchesLineSeparators]
            ), match.count >= 2, !match[1].isEmpty {
                throw GalleryParsingError.serverMessage(match[1])
            }
        }
        throw GalleryParsingError.missingRequiredElement("sign in result")
    }
}

public enum ProfileParser {
    private static let forumsBaseURL = "https://forums.e-hentai.org/"

    public static func parse(_ data: Data) throws -> UserProfile {
        let document = try makeDocument(data)
        guard let profileName = document.root.firstElement(withID: "profilename"),
              let displayName = profileName.elementChildren.first?.text.nonEmpty else {
            throw GalleryParsingError.missingRequiredElement("profile name")
        }
        return UserProfile(
            displayName: displayName,
            avatar: avatarURL(after: profileName)
        )
    }

    public static func parseNew(_ data: Data) throws -> UserProfile {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        if source.contains("ERR_CONNECTION_REFUSED") {
            return UserProfile()
        }

        let normalized = source
            .replacingOccurrences(of: "\\u003C", with: "<")
            .replacingOccurrences(of: "\\n", with: "")
            .replacingOccurrences(of: "\\\"", with: "")
            .replacingOccurrences(of: "\\t", with: "")
        let normalizedData = Data(normalized.utf8)
        let document = try makeDocument(normalizedData)

        if let userLinks = document.root.firstElement(withID: "userlinks"),
           let displayName = userLinks.firstElement(named: "a")?.text.nonEmpty {
            return UserProfile(
                displayName: displayName,
                avatar: avatarURL(after: userLinks)
            )
        }

        // LoginProfile.html is an Android capture whose attributes contain escaped `&quot;`.
        // The markup is intentionally preserved byte-for-byte, so use its stable visible label
        // as a fallback instead of rewriting the fixture.
        if let match = ParsingSupport.firstMatch(
            #"Logged in as:\s*<a\b[^>]*>([^<]+)</a>"#,
            in: normalized,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ), match.count >= 2, let displayName = match[1].nonEmpty {
            return UserProfile(displayName: displayName)
        }
        throw GalleryParsingError.missingRequiredElement("new profile name")
    }

    private static func makeDocument(_ data: Data) throws -> HTMLDocument {
        do {
            return try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
    }

    private static func avatarURL(after element: HTMLNode) -> String? {
        let container = element.nextElementSibling?.nextElementSibling
        let rawURL = (
            container?.elementChildren.first?.attribute("src")
                ?? container?.elementChildren.first?.firstElement(named: "img")?.attribute("src")
        )?.nonEmpty
        guard let rawURL else { return nil }
        if rawURL.hasPrefix("http://") || rawURL.hasPrefix("https://") {
            return rawURL
        }
        return URL(string: rawURL, relativeTo: URL(string: forumsBaseURL))?.absoluteString
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
