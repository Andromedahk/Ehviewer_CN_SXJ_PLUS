import CoreGraphics
import Foundation
import ImageIO

public struct ReaderImageMetadata: Equatable, Sendable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let frameCount: Int

    public init(pixelWidth: Int, pixelHeight: Int, frameCount: Int) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frameCount = frameCount
    }
}

public enum ReaderImageDecodingError: Error, Equatable, Sendable {
    case invalidData
    case missingDimensions
    case decodeFailed
}

/// ImageIO-backed decoder used by the UIKit reader. Large pages can be decoded directly to a
/// viewport-sized thumbnail, avoiding a full-resolution intermediate bitmap and any OpenGL path.
public enum ReaderImageDecoder {
    public static func metadata(for data: Data) throws -> ReaderImageMetadata {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            throw ReaderImageDecodingError.invalidData
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = number(properties[kCGImagePropertyPixelWidth]),
              let height = number(properties[kCGImagePropertyPixelHeight]),
              width > 0, height > 0 else {
            throw ReaderImageDecodingError.missingDimensions
        }
        return ReaderImageMetadata(
            pixelWidth: width,
            pixelHeight: height,
            frameCount: max(1, CGImageSourceGetCount(source))
        )
    }

    public static func decode(
        _ data: Data,
        maximumPixelDimension: Int? = nil
    ) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else {
            throw ReaderImageDecodingError.invalidData
        }

        if let maximumPixelDimension, maximumPixelDimension > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelDimension,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                options as CFDictionary
            ) else {
                throw ReaderImageDecodingError.decodeFailed
            }
            return image
        }

        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else {
            throw ReaderImageDecodingError.decodeFailed
        }
        return image
    }

    private static func number(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let value = value as? Int { return value }
        return nil
    }
}
