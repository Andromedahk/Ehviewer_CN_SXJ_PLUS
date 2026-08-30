import Foundation

enum HTMLDocumentError: Error {
    case invalidEncoding
}

final class HTMLNode {
    enum Kind {
        case document
        case element(name: String, attributes: [String: String])
        case text(String)
    }

    let kind: Kind
    weak var parent: HTMLNode?
    private(set) var children: [HTMLNode] = []

    init(kind: Kind) {
        self.kind = kind
    }

    var tagName: String? {
        guard case let .element(name, _) = kind else { return nil }
        return name
    }

    var elementChildren: [HTMLNode] {
        children.filter { $0.tagName != nil }
    }

    var text: String {
        var output = ""
        appendText(to: &output)
        return output.normalizedHTMLWhitespace
    }

    var ownText: String {
        children.compactMap { child in
            guard case let .text(value) = child.kind else { return nil }
            return value
        }.joined().normalizedHTMLWhitespace
    }

    /// Text as it appeared inside the element, preserving line breaks and spacing. This mirrors
    /// Jsoup's `wholeText()` and is needed for editable comment textareas.
    var wholeText: String {
        var output = ""
        appendWholeText(to: &output)
        return output
    }

    var innerHTML: String {
        children.map(\.serializedHTML).joined()
    }

    var previousElementSibling: HTMLNode? {
        guard let siblings = parent?.elementChildren,
              let index = siblings.firstIndex(where: { $0 === self }),
              index > siblings.startIndex else {
            return nil
        }
        return siblings[siblings.index(before: index)]
    }

    var nextElementSibling: HTMLNode? {
        guard let siblings = parent?.elementChildren,
              let index = siblings.firstIndex(where: { $0 === self }),
              index < siblings.index(before: siblings.endIndex) else {
            return nil
        }
        return siblings[siblings.index(after: index)]
    }

    func attribute(_ name: String) -> String? {
        guard case let .element(_, attributes) = kind else { return nil }
        return attributes[name.lowercased()]
    }

    func hasClass(_ name: String) -> Bool {
        attribute("class")?.split(whereSeparator: { $0.isWhitespace }).contains {
            $0.caseInsensitiveCompare(name) == .orderedSame
        } == true
    }

    func firstElement(where predicate: (HTMLNode) -> Bool) -> HTMLNode? {
        for child in children {
            if child.tagName != nil, predicate(child) {
                return child
            }
            if let match = child.firstElement(where: predicate) {
                return match
            }
        }
        return nil
    }

    func elements(where predicate: (HTMLNode) -> Bool) -> [HTMLNode] {
        var result: [HTMLNode] = []
        collectElements(where: predicate, into: &result)
        return result
    }

    func firstElement(withClass name: String) -> HTMLNode? {
        firstElement { $0.hasClass(name) }
    }

    func firstElement(withID id: String) -> HTMLNode? {
        firstElement { $0.attribute("id")?.caseInsensitiveCompare(id) == .orderedSame }
    }

    func elements(withClass name: String) -> [HTMLNode] {
        elements { $0.hasClass(name) }
    }

    func firstElement(named name: String) -> HTMLNode? {
        firstElement { $0.tagName == name.lowercased() }
    }

    func elements(named name: String) -> [HTMLNode] {
        let normalizedName = name.lowercased()
        return elements { $0.tagName == normalizedName }
    }

    func firstAncestor(where predicate: (HTMLNode) -> Bool) -> HTMLNode? {
        var candidate = parent
        while let node = candidate {
            if predicate(node) {
                return node
            }
            candidate = node.parent
        }
        return nil
    }

    fileprivate func append(_ child: HTMLNode) {
        child.parent = self
        children.append(child)
    }

    private func collectElements(
        where predicate: (HTMLNode) -> Bool,
        into result: inout [HTMLNode]
    ) {
        for child in children {
            if child.tagName != nil, predicate(child) {
                result.append(child)
            }
            child.collectElements(where: predicate, into: &result)
        }
    }

    private func appendText(to output: inout String) {
        switch kind {
        case .document:
            children.forEach { $0.appendText(to: &output) }
        case let .text(value):
            output += value
        case let .element(name, _):
            let separatesText = Self.blockElements.contains(name)
            if separatesText, output.last?.isWhitespace == false {
                output.append(" ")
            }
            children.forEach { $0.appendText(to: &output) }
            if separatesText, output.last?.isWhitespace == false {
                output.append(" ")
            }
        }
    }

    private func appendWholeText(to output: inout String) {
        switch kind {
        case .document, .element:
            children.forEach { $0.appendWholeText(to: &output) }
        case let .text(value):
            output += value
        }
    }

    private var serializedHTML: String {
        switch kind {
        case .document:
            return children.map(\.serializedHTML).joined()
        case let .text(value):
            return value.escapedHTMLText
        case let .element(name, attributes):
            let attributesText = attributes.keys.sorted().map { key in
                " \(key)=\"\(attributes[key, default: ""].escapedHTMLAttribute)\""
            }.joined()
            if Self.voidElements.contains(name) {
                return "<\(name)\(attributesText)>"
            }
            return "<\(name)\(attributesText)>\(innerHTML)</\(name)>"
        }
    }

    private static let blockElements: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "div", "dl", "dt", "dd", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header",
        "hr", "li", "main", "nav", "ol", "p", "pre", "section", "table", "tbody", "td", "tfoot",
        "th", "thead", "tr", "ul"
    ]

    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
        "source", "track", "wbr"
    ]
}

struct HTMLDocument {
    let root: HTMLNode

    init(data: Data) throws {
        guard let html = String(data: data, encoding: .utf8) else {
            throw HTMLDocumentError.invalidEncoding
        }
        var builder = HTMLTreeBuilder(html: html)
        root = builder.parse()
    }
}

private struct HTMLTreeBuilder {
    private let bytes: [UInt8]
    private var position = 0
    private let root: HTMLNode
    private var stack: [HTMLNode]

    init(html: String) {
        let document = HTMLNode(kind: .document)
        bytes = Array(html.utf8)
        root = document
        stack = [document]
    }

    mutating func parse() -> HTMLNode {
        while position < bytes.count {
            guard bytes[position] == 60 else {
                appendText(until: nextIndex(of: 60, from: position) ?? bytes.count)
                continue
            }
            if hasPrefix("<!--", at: position) {
                position = index(after: "-->", from: position + 4) ?? bytes.count
                continue
            }
            guard let tagEnd = tagEnd(startingAt: position + 1) else {
                appendText(until: bytes.count)
                continue
            }

            let rawToken = String(decoding: bytes[(position + 1)..<tagEnd], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            position = tagEnd + 1
            guard !rawToken.isEmpty,
                  !rawToken.hasPrefix("!"),
                  !rawToken.hasPrefix("?") else {
                continue
            }

            if rawToken.hasPrefix("/") {
                closeTag(named: tagName(in: String(rawToken.dropFirst())))
                continue
            }

            let isSelfClosing = rawToken.hasSuffix("/")
            let token = isSelfClosing ? String(rawToken.dropLast()) : rawToken
            let (name, attributes) = parseStartTag(token)
            guard !name.isEmpty else { continue }
            implicitlyClose(forOpeningTag: name)

            let node = HTMLNode(kind: .element(name: name, attributes: attributes))
            stack[stack.count - 1].append(node)
            if !isSelfClosing, !Self.voidElements.contains(name) {
                stack.append(node)
                if name == "script" || name == "style" {
                    appendRawText(untilClosingTag: name)
                }
            }
        }
        return root
    }

    private mutating func appendText(until end: Int) {
        guard end > position else { return }
        let rawText = String(decoding: bytes[position..<end], as: UTF8.self)
        stack[stack.count - 1].append(HTMLNode(kind: .text(rawText.decodingHTMLEntities)))
        position = end
    }

    private mutating func appendRawText(untilClosingTag name: String) {
        let marker = "</\(name)"
        guard let closeStart = index(ofASCII: marker, from: position) else {
            appendText(until: bytes.count)
            return
        }
        appendText(until: closeStart)
    }

    private mutating func closeTag(named name: String) {
        guard !name.isEmpty,
              let index = stack.lastIndex(where: { $0.tagName == name }) else {
            return
        }
        stack.removeSubrange(index..<stack.count)
    }

    private mutating func implicitlyClose(forOpeningTag name: String) {
        let shouldClose: Set<String>
        switch name {
        case "li": shouldClose = ["li"]
        case "tr": shouldClose = ["tr"]
        case "td", "th": shouldClose = ["td", "th"]
        case "option": shouldClose = ["option"]
        case "p": shouldClose = ["p"]
        default: return
        }
        if let last = stack.last?.tagName, shouldClose.contains(last) {
            stack.removeLast()
        }
    }

    private func parseStartTag(_ token: String) -> (String, [String: String]) {
        var index = token.startIndex
        skipWhitespace(in: token, index: &index)
        let nameStart = index
        while index < token.endIndex, isNameCharacter(token[index]) {
            index = token.index(after: index)
        }
        let name = token[nameStart..<index].lowercased()
        var attributes: [String: String] = [:]

        while index < token.endIndex {
            skipWhitespace(in: token, index: &index)
            guard index < token.endIndex else { break }
            let keyStart = index
            while index < token.endIndex,
                  !token[index].isWhitespace,
                  token[index] != "=" {
                index = token.index(after: index)
            }
            let key = token[keyStart..<index].lowercased()
            skipWhitespace(in: token, index: &index)
            var value = ""
            if index < token.endIndex, token[index] == "=" {
                index = token.index(after: index)
                skipWhitespace(in: token, index: &index)
                if index < token.endIndex, token[index] == "\"" || token[index] == "'" {
                    let quote = token[index]
                    index = token.index(after: index)
                    let valueStart = index
                    while index < token.endIndex, token[index] != quote {
                        index = token.index(after: index)
                    }
                    value = String(token[valueStart..<index])
                    if index < token.endIndex {
                        index = token.index(after: index)
                    }
                } else {
                    let valueStart = index
                    while index < token.endIndex, !token[index].isWhitespace {
                        index = token.index(after: index)
                    }
                    value = String(token[valueStart..<index])
                }
            }
            if !key.isEmpty {
                attributes[key] = value.decodingHTMLEntities
            }
        }
        return (name, attributes)
    }

    private func tagName(in token: String) -> String {
        token.prefix { isNameCharacter($0) }.lowercased()
    }

    private func tagEnd(startingAt start: Int) -> Int? {
        var activeQuote: UInt8?
        var index = start
        while index < bytes.count {
            let byte = bytes[index]
            if let quote = activeQuote {
                if byte == quote { activeQuote = nil }
            } else if byte == 34 || byte == 39 {
                activeQuote = byte
            } else if byte == 62 {
                return index
            }
            index += 1
        }
        return nil
    }

    private func nextIndex(of byte: UInt8, from start: Int) -> Int? {
        bytes[start...].firstIndex(of: byte)
    }

    private func hasPrefix(_ value: String, at index: Int) -> Bool {
        let valueBytes = Array(value.utf8)
        guard index + valueBytes.count <= bytes.count else { return false }
        return bytes[index..<(index + valueBytes.count)].elementsEqual(valueBytes)
    }

    private func index(after marker: String, from start: Int) -> Int? {
        index(ofASCII: marker, from: start).map { $0 + marker.utf8.count }
    }

    private func index(ofASCII marker: String, from start: Int) -> Int? {
        let markerBytes = Array(marker.lowercased().utf8)
        guard !markerBytes.isEmpty, start < bytes.count, markerBytes.count <= bytes.count else {
            return nil
        }
        let lastStart = bytes.count - markerBytes.count
        guard start <= lastStart else { return nil }
        for candidate in start...lastStart {
            var matches = true
            for offset in markerBytes.indices {
                let byte = bytes[candidate + offset]
                let lowercased = byte >= 65 && byte <= 90 ? byte + 32 : byte
                if lowercased != markerBytes[offset] {
                    matches = false
                    break
                }
            }
            if matches { return candidate }
        }
        return nil
    }

    private func skipWhitespace(in value: String, index: inout String.Index) {
        while index < value.endIndex, value[index].isWhitespace {
            index = value.index(after: index)
        }
    }

    private func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == ":" || character == "-"
    }

    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
        "source", "track", "wbr"
    ]
}

private extension String {
    var normalizedHTMLWhitespace: String {
        split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    var decodingHTMLEntities: String {
        guard contains("&") else { return self }
        var output = ""
        var cursor = startIndex
        while let ampersand = self[cursor...].firstIndex(of: "&") {
            output += self[cursor..<ampersand]
            guard let semicolon = self[ampersand...].firstIndex(of: ";"),
                  distance(from: ampersand, to: semicolon) <= 12 else {
                output.append("&")
                cursor = index(after: ampersand)
                continue
            }
            let entityStart = index(after: ampersand)
            let entity = String(self[entityStart..<semicolon])
            if let decoded = Self.decodeEntity(entity) {
                output += decoded
                cursor = index(after: semicolon)
            } else {
                output += self[ampersand...semicolon]
                cursor = index(after: semicolon)
            }
        }
        output += self[cursor...]
        return output
    }

    private static func decodeEntity(_ entity: String) -> String? {
        let named = [
            "amp": "&", "apos": "'", "gt": ">", "lt": "<", "nbsp": " ", "quot": "\""
        ]
        if let value = named[entity.lowercased()] {
            return value
        }
        let number: UInt32?
        if entity.lowercased().hasPrefix("#x") {
            number = UInt32(entity.dropFirst(2), radix: 16)
        } else if entity.hasPrefix("#") {
            number = UInt32(entity.dropFirst(), radix: 10)
        } else {
            number = nil
        }
        guard let number, let scalar = UnicodeScalar(number) else { return nil }
        return String(scalar)
    }

    var escapedHTMLText: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    var escapedHTMLAttribute: String {
        escapedHTMLText.replacingOccurrences(of: "\"", with: "&quot;")
    }
}
