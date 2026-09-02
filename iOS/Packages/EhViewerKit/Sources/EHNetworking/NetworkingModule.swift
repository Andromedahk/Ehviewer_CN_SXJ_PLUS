import Foundation

public enum EHNetworkingModule {
    public static let name = "EHNetworking"
}

public enum EHRequestHeaders {
    public static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/118.0.0.0 Safari/537.36"

    public static let defaults: [String: String] = [
        "User-Agent": userAgent,
        "Accept": "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8",
        "Accept-Language": "zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7"
    ]
}

/// Keeps requests that reuse browser-issued cookies on the same User-Agent as the WebView that
/// obtained them. Cloudflare binds clearance state to a stable browser environment, so changing
/// this value between the interactive challenge and URLSession validation can cause a loop.
public final class RequestUserAgentStore: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: String

    public init(initialValue: String = EHRequestHeaders.userAgent) {
        storedValue = Self.normalized(initialValue) ?? EHRequestHeaders.userAgent
    }

    public var value: String {
        lock.withLock { storedValue }
    }

    @discardableResult
    public func update(_ userAgent: String) -> Bool {
        guard let normalized = Self.normalized(userAgent) else { return false }
        lock.withLock {
            storedValue = normalized
        }
        return true
    }

    private static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

public struct RetryPolicy: Sendable, Equatable {
    /// Total attempts, including the first request.
    public let maximumAttempts: Int
    public let initialDelaySeconds: Double
    public let maximumDelaySeconds: Double
    public let jitterRatio: Double

    public init(
        maximumAttempts: Int = 3,
        initialDelaySeconds: Double = 0.5,
        maximumDelaySeconds: Double = 8,
        jitterRatio: Double = 0.2
    ) {
        self.maximumAttempts = max(1, maximumAttempts)
        self.initialDelaySeconds = max(0, initialDelaySeconds)
        self.maximumDelaySeconds = max(0, maximumDelaySeconds)
        self.jitterRatio = min(max(0, jitterRatio), 1)
    }
}

public enum RedirectPolicy: Sendable, Equatable {
    case follow(maximum: Int = 10)
    case sameOrigin(maximum: Int = 10)
    case doNotFollow
}

public struct NetworkConfiguration: Sendable, Equatable {
    /// `nil` means that the app does not add a business timeout. URLSession may still terminate a
    /// transfer for transport-level failures or a resource timeout supplied by the system.
    public let requestTimeoutSeconds: Int?
    public let resourceTimeoutSeconds: Int?
    public let maximumConnectionsPerHost: Int
    public let waitsForConnectivity: Bool
    public let cacheMemoryCapacityBytes: Int
    public let cacheDiskCapacityBytes: Int
    public let defaultHeaders: [String: String]
    public let retryPolicy: RetryPolicy
    public let redirectPolicy: RedirectPolicy

    public init(
        requestTimeoutSeconds: Int? = 30,
        resourceTimeoutSeconds: Int? = nil,
        maximumConnectionsPerHost: Int = 6,
        waitsForConnectivity: Bool = true,
        cacheMemoryCapacityBytes: Int = 16 * 1_024 * 1_024,
        cacheDiskCapacityBytes: Int = 50 * 1_024 * 1_024,
        defaultHeaders: [String: String] = EHRequestHeaders.defaults,
        retryPolicy: RetryPolicy = RetryPolicy(),
        redirectPolicy: RedirectPolicy = .follow()
    ) {
        self.requestTimeoutSeconds = requestTimeoutSeconds.map { max(1, $0) }
        self.resourceTimeoutSeconds = resourceTimeoutSeconds.map { max(1, $0) }
        self.maximumConnectionsPerHost = max(1, maximumConnectionsPerHost)
        self.waitsForConnectivity = waitsForConnectivity
        self.cacheMemoryCapacityBytes = max(0, cacheMemoryCapacityBytes)
        self.cacheDiskCapacityBytes = max(0, cacheDiskCapacityBytes)
        self.defaultHeaders = defaultHeaders
        self.retryPolicy = retryPolicy
        self.redirectPolicy = redirectPolicy
    }
}
