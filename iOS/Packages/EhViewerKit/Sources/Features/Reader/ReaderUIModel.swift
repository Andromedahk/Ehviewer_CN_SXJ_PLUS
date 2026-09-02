import Foundation
import ReaderCore

public enum ReaderDisplayMode: String, CaseIterable, Codable, Hashable, Sendable {
    case paged
    case continuous

    public var title: String {
        switch self {
        case .paged: "分页"
        case .continuous: "连续"
        }
    }

    public var systemImage: String {
        switch self {
        case .paged: "rectangle.on.rectangle"
        case .continuous: "rectangle.stack"
        }
    }
}

public enum ReaderUIDirection: String, CaseIterable, Codable, Hashable, Sendable {
    case leftToRight
    case rightToLeft
    case vertical

    public init(configurationValue: String) {
        self = ReaderUIDirection(rawValue: configurationValue) ?? .rightToLeft
    }

    public var title: String {
        switch self {
        case .leftToRight: "从左到右"
        case .rightToLeft: "从右到左"
        case .vertical: "从上到下"
        }
    }

    public var isVertical: Bool { self == .vertical }
}

public enum ReaderLayoutPolicy {
    /// Vertical reading is always a continuous page stream. Horizontal directions still honor
    /// the reader's explicit paged/continuous selection.
    public static func displayMode(
        requested: ReaderDisplayMode,
        direction: ReaderUIDirection
    ) -> ReaderDisplayMode {
        direction.isVertical ? .continuous : requested
    }

    /// The collection view is black, so this gap becomes a stable separator between pages.
    public static func pageSpacing(displayMode: ReaderDisplayMode) -> CGFloat {
        displayMode == .continuous ? 8 : 0
    }
}

public enum ReaderUIScaling: String, CaseIterable, Codable, Hashable, Sendable {
    case fitWidth
    case fitHeight
    case original
    case smart

    public init(configurationValue: String) {
        self = ReaderUIScaling(rawValue: configurationValue) ?? .smart
    }
}

public enum ReaderUIStartPosition: String, CaseIterable, Codable, Hashable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case center

    public init(configurationValue: String) {
        self = ReaderUIStartPosition(rawValue: configurationValue) ?? .topRight
    }

    public var horizontalAlignment: CGFloat {
        switch self {
        case .topLeft, .bottomLeft: 0
        case .topRight, .bottomRight: 1
        case .center: 0.5
        }
    }

    public var verticalAlignment: CGFloat {
        switch self {
        case .topLeft, .topRight: 0
        case .bottomLeft, .bottomRight: 1
        case .center: 0.5
        }
    }
}

public enum ReaderHUDFormatter {
    public static func batteryPercentage(level: Float) -> Int? {
        guard level.isFinite, level >= 0 else { return nil }
        return min(100, max(0, Int((level * 100).rounded())))
    }

    public static func pageText(page: Int, pageCount: Int) -> String {
        let clamped = ReaderViewportPolicy.clampedPage(page, pageCount: pageCount)
        return "\(pageCount > 0 ? clamped + 1 : 0) / \(max(0, pageCount))"
    }
}

public enum ReaderViewportPolicy {
    public static func displaySize(
        imageSize: CGSize,
        viewport: CGSize,
        scaling: ReaderUIScaling
    ) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              viewport.width > 0, viewport.height > 0 else {
            return .zero
        }
        let widthScale = viewport.width / imageSize.width
        let heightScale = viewport.height / imageSize.height
        let scale: CGFloat = switch scaling {
        case .fitWidth:
            widthScale
        case .fitHeight:
            heightScale
        case .original:
            1
        case .smart:
            min(1, min(widthScale, heightScale))
        }
        return CGSize(
            width: max(1, imageSize.width * scale),
            height: max(1, imageSize.height * scale)
        )
    }

    public static func continuousItemSize(
        imageSize: CGSize?,
        viewport: CGSize,
        direction: ReaderUIDirection
    ) -> CGSize {
        guard let imageSize, imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: max(1, viewport.width), height: max(1, viewport.height))
        }
        if direction.isVertical {
            let width = max(1, viewport.width)
            return CGSize(width: width, height: max(1, width * imageSize.height / imageSize.width))
        }
        let height = max(1, viewport.height)
        return CGSize(width: max(1, height * imageSize.width / imageSize.height), height: height)
    }

    public static func clampedPage(_ page: Int, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        return min(max(0, page), pageCount - 1)
    }
}
