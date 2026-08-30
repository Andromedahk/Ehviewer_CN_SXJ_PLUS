import Foundation

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Clipboard access is deliberately explicit: callers invoke it from a user action.
public enum ClipboardLinkAction {
    public static func readText() -> String? {
        #if canImport(UIKit)
        return UIPasteboard.general.string
        #elseif canImport(AppKit)
        return NSPasteboard.general.string(forType: .string)
        #else
        return nil
        #endif
    }

    public static func extractGalleryURL(from text: String) -> URL? {
        ExternalEntryRouter.extractURL(from: text)
    }
}
