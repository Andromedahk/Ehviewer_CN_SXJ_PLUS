import Foundation

public struct Tag: Codable, Equatable, Hashable, Sendable {
    public let english: String
    public let chinese: String

    public init(english: String, chinese: String) {
        self.english = english
        self.chinese = chinese
    }

    public init(content: String) throws {
        try self.init(encodedContent: content)
    }

    /// Decodes the legacy Android payload: the English key, CR, then Base64 UTF-8 Chinese text.
    public init(encodedContent: String) throws {
        let components = encodedContent.split(separator: "\r", omittingEmptySubsequences: false)
        guard components.count >= 2,
              let data = Data(base64Encoded: String(components[1]), options: [.ignoreUnknownCharacters]),
              let chinese = String(data: data, encoding: .utf8) else {
            throw DomainModelError.invalidTagPayload
        }
        self.english = encodedContent
        self.chinese = chinese
    }

    public func involves(_ text: String) -> Bool {
        english.contains(text) || chinese.contains(text)
    }

    public func involve(_ text: String) -> Bool {
        involves(text)
    }
}
