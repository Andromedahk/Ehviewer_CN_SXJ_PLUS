import Features
import Foundation

/// AppShell adapter for operating-system events. Parsing stays in Features so it is testable
/// without launching the app.
enum DeepLinkRouter {
    static func route(for url: URL) -> ExternalEntryRoute {
        let route = ExternalEntryRouter.route(for: url)
        guard case let .imageFile(imageURL) = route else { return route }

        guard let appGroupURL = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.org.ehviewer.ios") else {
            return .invalid("无法访问分享图片的临时目录。")
        }
        let incomingURL = appGroupURL.appendingPathComponent("Incoming", isDirectory: true)
        let incomingPath = incomingURL.standardizedFileURL.path.hasSuffix("/")
            ? incomingURL.standardizedFileURL.path
            : incomingURL.standardizedFileURL.path + "/"
        guard imageURL.standardizedFileURL.path.hasPrefix(incomingPath) else {
            return .invalid("分享图片来源无效。")
        }
        return route
    }

    static func route(forSharedText text: String) -> ExternalEntryRoute {
        ExternalEntryRouter.route(forSharedText: text)
    }

    static func routeFromClipboard() -> ExternalEntryRoute {
        ExternalEntryRouter.routeFromClipboard()
    }
}
