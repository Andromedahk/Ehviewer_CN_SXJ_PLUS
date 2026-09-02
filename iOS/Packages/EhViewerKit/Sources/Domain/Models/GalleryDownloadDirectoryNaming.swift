import Foundation

/// Produces the stable, user-visible gallery folder name used by Android's SpiderDen.
public enum GalleryDownloadDirectoryNaming {
    private static let maximumUTF8Length = 255
    private static let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|")
        .union(.controlCharacters)

    public static func directoryName(for gallery: Gallery) -> String {
        directoryName(
            gid: gallery.gid,
            title: preferredTitle(title: gallery.title, titleJpn: gallery.titleJpn)
        )
    }

    public static func directoryName(gid: Int64, title: String?) -> String {
        let normalizedTitle = sanitize(title) ?? "gallery"
        return truncateUTF8("\(gid)-\(normalizedTitle)", to: maximumUTF8Length)
    }

    public static func preferredTitle(title: String?, titleJpn: String?) -> String? {
        if let title = nonempty(title) { return title }
        return nonempty(titleJpn)
    }

    private static func sanitize(_ value: String?) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars.filter { !forbidden.contains($0) }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func truncateUTF8(_ value: String, to maximumLength: Int) -> String {
        guard value.utf8.count > maximumLength else { return value }
        var result = ""
        result.reserveCapacity(maximumLength)
        for character in value {
            let candidate = result + String(character)
            guard candidate.utf8.count <= maximumLength else { break }
            result = candidate
        }
        return result
    }
}
