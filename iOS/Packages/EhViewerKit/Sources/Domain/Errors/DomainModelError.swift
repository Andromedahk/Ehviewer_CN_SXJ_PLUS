/// Stable validation failures raised while constructing or decoding domain values.
///
/// The error deliberately contains no response body, cookie, token, or file path. Callers can
/// use the cases for recovery and diagnostics without accidentally retaining sensitive input.
public enum DomainModelError: Error, Equatable, Sendable {
    case invalidTagPayload
    case invalidSpiderInfo(SpiderInfoFailure)
}

public enum SpiderInfoFailure: String, Error, Equatable, Sendable {
    case missingHeader
    case unsupportedVersion
    case invalidStartPage
    case invalidGalleryID
    case missingToken
    case invalidPreviewPages
    case invalidPreviewPerPage
    case invalidPageCount
    case invalidPageEntry
    case duplicatePageEntry
}
