import Foundation

public enum HTTPMethod: String, Sendable, Equatable {
    case get = "GET"
    case head = "HEAD"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
    case options = "OPTIONS"

    public var isIdempotent: Bool {
        switch self {
        case .get, .head, .put, .delete, .options:
            true
        case .post, .patch:
            false
        }
    }
}

public enum RequestRetryBehavior: Sendable, Equatable {
    /// Retry only methods whose HTTP semantics are idempotent.
    case automatic
    case never
    /// The caller confirms that this request is safe to repeat, for example because it has an
    /// idempotency key or the server guarantees that it was not committed.
    case idempotent
}

public enum NetworkCachePolicy: Sendable, Equatable {
    case useProtocolPolicy
    case reloadIgnoringLocalCache
    case returnCacheElseLoad
    case returnCacheOnly

    var foundationValue: URLRequest.CachePolicy {
        switch self {
        case .useProtocolPolicy:
            .useProtocolCachePolicy
        case .reloadIgnoringLocalCache:
            .reloadIgnoringLocalCacheData
        case .returnCacheElseLoad:
            .returnCacheDataElseLoad
        case .returnCacheOnly:
            .returnCacheDataDontLoad
        }
    }
}

public struct NetworkRequest: Sendable, Equatable {
    public let url: URL
    public let method: HTTPMethod
    public let headers: [String: String]
    public let body: Data?
    public let cachePolicy: NetworkCachePolicy
    public let timeoutSeconds: Int?
    public let retryBehavior: RequestRetryBehavior
    public let retryPolicy: RetryPolicy?
    public let redirectPolicy: RedirectPolicy?

    public init(
        url: URL,
        method: HTTPMethod = .get,
        headers: [String: String] = [:],
        body: Data? = nil,
        cachePolicy: NetworkCachePolicy = .useProtocolPolicy,
        timeoutSeconds: Int? = nil,
        retryBehavior: RequestRetryBehavior = .automatic,
        retryPolicy: RetryPolicy? = nil,
        redirectPolicy: RedirectPolicy? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.cachePolicy = cachePolicy
        self.timeoutSeconds = timeoutSeconds.map { max(1, $0) }
        self.retryBehavior = retryBehavior
        self.retryPolicy = retryPolicy
        self.redirectPolicy = redirectPolicy
    }

    var permitsRetry: Bool {
        switch retryBehavior {
        case .automatic:
            method.isIdempotent
        case .never:
            false
        case .idempotent:
            true
        }
    }
}

public enum NetworkResponseSource: String, Sendable, Equatable {
    case network
    case localCache
    case unknown
}

public struct NetworkResponse: Sendable, Equatable {
    public let data: Data
    public let url: URL?
    public let statusCode: Int
    public let headers: [String: String]
    public let redirectChain: [URL]
    public let attemptCount: Int
    public let source: NetworkResponseSource

    public init(
        data: Data,
        url: URL?,
        statusCode: Int,
        headers: [String: String],
        redirectChain: [URL],
        attemptCount: Int,
        source: NetworkResponseSource
    ) {
        self.data = data
        self.url = url
        self.statusCode = statusCode
        self.headers = headers
        self.redirectChain = redirectChain
        self.attemptCount = attemptCount
        self.source = source
    }
}

public struct NetworkCacheUsage: Sendable, Equatable {
    public let currentMemoryBytes: Int
    public let memoryCapacityBytes: Int
    public let currentDiskBytes: Int
    public let diskCapacityBytes: Int
}
