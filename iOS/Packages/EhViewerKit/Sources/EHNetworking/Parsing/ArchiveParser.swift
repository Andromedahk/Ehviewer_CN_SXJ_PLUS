import Domain
import Foundation

public enum ArchiveParser {
    public static func parse(_ data: Data) throws -> ArchiveResult {
        let document = try document(from: data)
        let form = document.root.firstElement {
            $0.tagName == "form"
                && $0.attribute("id")?.caseInsensitiveCompare("hathdl_form") == .orderedSame
        }
        let parameterOr = form?.attribute("action").flatMap(queryParameterOr) ?? ""
        let options = document.root.elements(named: "a").compactMap { link -> ArchiveOption? in
            guard let resolution = capture(
                #"do_hathdl\('([0-9]+|org)'\)"#,
                in: link.attribute("onclick") ?? ""
            ) else {
                return nil
            }
            return ArchiveOption(resolution: resolution, name: link.text)
        }
        return ArchiveResult(parameterOr: parameterOr, options: options)
    }

    public static func parseArchiver(_ data: Data) throws -> ArchiverData {
        let document = try document(from: data)
        var result = ArchiverData()
        result.funds = document.root.elements(where: {
            $0.ownText.localizedCaseInsensitiveContains("available funds")
        }).first?.text

        for form in document.root.elements(named: "form") {
            guard let type = form.elements(named: "input").first(where: {
                $0.attribute("name") == "dltype"
            })?.attribute("value"), type == "org" || type == "res" else {
                continue
            }
            let container = form.parent
            let cost = container?.elementChildren.first(where: {
                $0.text.localizedCaseInsensitiveContains("download cost")
            })?.text.replacingPrefix("Download Cost:")
            let size = container?.elementChildren.first(where: {
                $0.text.localizedCaseInsensitiveContains("estimated size")
            })?.text.replacingPrefix("Estimated Size:")
            if type == "org" {
                result.originalCost = cost
                result.originalSize = size
                result.originalURL = form.attribute("action")
            } else {
                result.resampleCost = cost
                result.resampleSize = size
                result.resampleURL = form.attribute("action")
            }
        }
        return result
    }

    public static func parseArchiverDownloadURL(_ data: Data) throws -> String? {
        let document = try document(from: data)
        return document.root.elements(named: "a").first(where: {
            $0.text.localizedCaseInsensitiveContains("Click Here To Start Downloading")
        })?.attribute("href")
    }

    public static func parseArchiverContinuationURL(_ data: Data) throws -> String? {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        return capture(#"document\.location\s*=\s*[\"']([^\"']+)[\"']"#, in: source)
    }

    private static func document(from data: Data) throws -> HTMLDocument {
        guard let source = String(data: data, encoding: .utf8) else {
            throw GalleryParsingError.invalidEncoding
        }
        if source.contains("This page requires you to log on.</p>") {
            throw GalleryParsingError.authenticationRequired
        }
        do {
            return try HTMLDocument(data: data)
        } catch {
            throw GalleryParsingError.invalidEncoding
        }
    }

    private static func queryParameterOr(_ value: String) -> String? {
        URLComponents(string: value)?.queryItems?.first(where: { $0.name == "or" })?.value
    }

    private static func capture(_ pattern: String, in value: String) -> String? {
        guard let match = ParsingSupport.firstMatch(pattern, in: value), match.count >= 2 else {
            return nil
        }
        return match[1]
    }
}

private extension String {
    func replacingPrefix(_ prefix: String) -> String? {
        let range = range(of: prefix, options: [.anchored, .caseInsensitive])
        guard let range else { return nil }
        let value = self[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
