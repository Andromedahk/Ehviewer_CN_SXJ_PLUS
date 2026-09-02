import Domain
import Foundation

public actor EhAPIClient {
    private var configuration: NetworkConfiguration
    private var advancedConfiguration: AdvancedNetworkConfiguration
    private let logger: any AppLogger
    private var session: URLSession
    private let cache: URLCache
    private let cookieStore: CookieStore
    private let siteRouter: SiteRouter
    private let userAgentProvider: @Sendable () -> String
    private var hostResolver: HostResolver

    public init(
        configuration: NetworkConfiguration = NetworkConfiguration(),
        advancedConfiguration: AdvancedNetworkConfiguration = AdvancedNetworkConfiguration(),
        cookieStore: CookieStore = CookieStore(),
        siteRouter: SiteRouter = SiteRouter(),
        hostResolver: HostResolver? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil,
        urlCache: URLCache? = nil,
        userAgentProvider: @escaping @Sendable () -> String = { EHRequestHeaders.userAgent },
        logger: any AppLogger = NoopLogger()
    ) {
        self.configuration = configuration
        self.advancedConfiguration = advancedConfiguration
        self.logger = logger
        self.cookieStore = cookieStore
        self.siteRouter = siteRouter
        self.userAgentProvider = userAgentProvider
        self.hostResolver = hostResolver ?? HostResolver(
            configuration: advancedConfiguration.hostResolution
        )

        let urlCache = urlCache ?? URLCache(
            memoryCapacity: configuration.cacheMemoryCapacityBytes,
            diskCapacity: configuration.cacheDiskCapacityBytes,
            diskPath: nil
        )
        cache = urlCache

        session = Self.makeSession(
            configuration: configuration,
            advancedConfiguration: advancedConfiguration,
            cache: urlCache,
            sessionConfiguration: sessionConfiguration
        )
    }

    public func start() {
        logger.debug(
            "Networking module is ready",
            metadata: ["timeout": configuration.requestTimeoutSeconds.map(String.init) ?? "none"]
        )
        if advancedConfiguration.domainFronting == .enabled {
            logger.notice(
                "Domain fronting is unavailable for URLSession; using ordinary HTTPS"
            )
        }
    }

    /// Rebuilds the URLSession and host resolver after the Settings feature changes networking
    /// preferences. Existing requests are cancelled so no request continues with mixed policies.
    public func apply(
        configuration: NetworkConfiguration,
        advancedConfiguration: AdvancedNetworkConfiguration
    ) {
        session.invalidateAndCancel()
        self.configuration = configuration
        self.advancedConfiguration = advancedConfiguration
        hostResolver = HostResolver(configuration: advancedConfiguration.hostResolution)
        session = Self.makeSession(
            configuration: configuration,
            advancedConfiguration: advancedConfiguration,
            cache: cache,
            sessionConfiguration: nil
        )
        start()
    }

    public func advancedCapabilities() -> AdvancedNetworkCapabilities {
        advancedConfiguration.capabilities
    }

    public func domainFrontingDisposition() -> DomainFrontingDisposition {
        advancedConfiguration.domainFrontingPolicy.disposition
    }

    public func resolveHost(_ host: String) async throws -> HostResolutionResult {
        try await hostResolver.resolve(host: host)
    }

    public func selectedSite() async -> GallerySite {
        await siteRouter.selectedSite()
    }

    public func switchSite(to site: GallerySite) async {
        await siteRouter.switchSite(to: site)
    }

    public func url(for endpoint: SiteEndpoint) async throws -> URL {
        try await siteRouter.url(for: endpoint)
    }

    public func execute(
        _ endpoint: SiteEndpoint,
        method: HTTPMethod = .get,
        headers: [String: String] = [:],
        body: Data? = nil,
        cachePolicy: NetworkCachePolicy = .useProtocolPolicy,
        timeoutSeconds: Int? = nil,
        retryBehavior: RequestRetryBehavior = .automatic,
        retryPolicy: RetryPolicy? = nil,
        redirectPolicy: RedirectPolicy? = nil
    ) async throws -> NetworkResponse {
        let endpointURL = try await siteRouter.url(for: endpoint)
        return try await execute(NetworkRequest(
            url: endpointURL,
            method: method,
            headers: headers,
            body: body,
            cachePolicy: cachePolicy,
            timeoutSeconds: timeoutSeconds,
            retryBehavior: retryBehavior,
            retryPolicy: retryPolicy,
            redirectPolicy: redirectPolicy
        ))
    }

    /// Performs one logical request. Cancelling the caller's task cancels URLSession and any retry
    /// delay. Only idempotent requests are retried unless the caller explicitly opts in.
    public func execute(_ request: NetworkRequest) async throws -> NetworkResponse {
        let retryPolicy = request.retryPolicy ?? configuration.retryPolicy
        let maximumAttempts = request.permitsRetry ? retryPolicy.maximumAttempts : 1
        let urlRequest = makeURLRequest(from: request)
        var attempt = 1

        while true {
            do {
                try Task.checkCancellation()
                let delegate = RequestSessionDelegate(
                    policy: request.redirectPolicy ?? configuration.redirectPolicy,
                    cookieStore: cookieStore
                )
                let (data, response) = try await session.data(for: urlRequest, delegate: delegate)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw AppError.network(.badResponse)
                }
                if let responseURL = httpResponse.url {
                    cookieStore.setCookies(
                        from: Self.stringHeaders(from: httpResponse),
                        for: responseURL
                    )
                }

                let redirectSnapshot = delegate.snapshot()
                if redirectSnapshot.exceededMaximum {
                    throw AppError.network(.badResponse)
                }

                let statusCode = httpResponse.statusCode
                if request.permitsRetry,
                   attempt < maximumAttempts,
                   NetworkErrorMapper.isRetryable(statusCode: statusCode) {
                    let delay = retryDelay(
                        policy: retryPolicy,
                        afterAttempt: attempt,
                        response: httpResponse
                    )
                    logRetry(attempt: attempt, statusCode: statusCode, delay: delay)
                    try await sleep(seconds: delay)
                    attempt += 1
                    continue
                }

                guard statusCode < 400 else {
                    throw NetworkErrorMapper.map(statusCode: statusCode)
                }

                return NetworkResponse(
                    data: data,
                    url: httpResponse.url,
                    statusCode: statusCode,
                    headers: Self.stringHeaders(from: httpResponse),
                    redirectChain: redirectSnapshot.chain,
                    attemptCount: attempt,
                    source: redirectSnapshot.source
                )
            } catch {
                if Task.isCancelled || error is CancellationError
                    || (error as? URLError)?.code == .cancelled {
                    throw AppError.cancelled
                }
                if let appError = error as? AppError {
                    throw appError
                }
                if request.permitsRetry,
                   attempt < maximumAttempts,
                   NetworkErrorMapper.isRetryable(error) {
                    let delay = retryDelay(policy: retryPolicy, afterAttempt: attempt, response: nil)
                    logRetry(attempt: attempt, statusCode: nil, delay: delay)
                    try await sleep(seconds: delay)
                    attempt += 1
                    continue
                }
                throw NetworkErrorMapper.map(error)
            }
        }
    }

    /// Streams a response while reporting byte progress. ReaderCore uses this instead of loading
    /// an image through a second unmanaged URLSession, preserving cookies, redirects and network
    /// settings on the shared client.
    public func executeStreaming(
        _ request: NetworkRequest,
        progress: @escaping @Sendable (Int64, Int64?) async -> Void
    ) async throws -> NetworkResponse {
        let retryPolicy = request.retryPolicy ?? configuration.retryPolicy
        let maximumAttempts = request.permitsRetry ? retryPolicy.maximumAttempts : 1
        let urlRequest = makeURLRequest(from: request)
        var attempt = 1

        while true {
            do {
                try Task.checkCancellation()
                let delegate = RequestSessionDelegate(
                    policy: request.redirectPolicy ?? configuration.redirectPolicy,
                    cookieStore: cookieStore
                )
                let (bytes, response) = try await session.bytes(for: urlRequest, delegate: delegate)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw AppError.network(.badResponse)
                }
                if let responseURL = httpResponse.url {
                    cookieStore.setCookies(
                        from: Self.stringHeaders(from: httpResponse),
                        for: responseURL
                    )
                }

                let redirectSnapshot = delegate.snapshot()
                if redirectSnapshot.exceededMaximum {
                    throw AppError.network(.badResponse)
                }
                let statusCode = httpResponse.statusCode
                if request.permitsRetry,
                   attempt < maximumAttempts,
                   NetworkErrorMapper.isRetryable(statusCode: statusCode) {
                    let delay = retryDelay(
                        policy: retryPolicy,
                        afterAttempt: attempt,
                        response: httpResponse
                    )
                    logRetry(attempt: attempt, statusCode: statusCode, delay: delay)
                    try await sleep(seconds: delay)
                    attempt += 1
                    continue
                }
                guard statusCode < 400 else {
                    throw NetworkErrorMapper.map(statusCode: statusCode)
                }

                let expectedLength = httpResponse.expectedContentLength > 0
                    ? httpResponse.expectedContentLength
                    : nil
                var data = Data()
                if let expectedLength, let capacity = Int(exactly: expectedLength) {
                    data.reserveCapacity(capacity)
                }
                await progress(0, expectedLength)
                var received: Int64 = 0
                var nextReport: Int64 = 64 * 1_024
                for try await byte in bytes {
                    try Task.checkCancellation()
                    data.append(byte)
                    received += 1
                    if received >= nextReport {
                        await progress(received, expectedLength)
                        nextReport = received + 64 * 1_024
                    }
                }
                await progress(received, expectedLength)
                if let expectedLength, received < expectedLength {
                    throw AppError.network(.connectionLost)
                }

                return NetworkResponse(
                    data: data,
                    url: httpResponse.url,
                    statusCode: statusCode,
                    headers: Self.stringHeaders(from: httpResponse),
                    redirectChain: redirectSnapshot.chain,
                    attemptCount: attempt,
                    source: redirectSnapshot.source
                )
            } catch {
                if Task.isCancelled || error is CancellationError
                    || (error as? URLError)?.code == .cancelled {
                    throw AppError.cancelled
                }
                if let appError = error as? AppError {
                    throw appError
                }
                if request.permitsRetry,
                   attempt < maximumAttempts,
                   NetworkErrorMapper.isRetryable(error) {
                    let delay = retryDelay(policy: retryPolicy, afterAttempt: attempt, response: nil)
                    logRetry(attempt: attempt, statusCode: nil, delay: delay)
                    try await sleep(seconds: delay)
                    attempt += 1
                    continue
                }
                throw NetworkErrorMapper.map(error)
            }
        }
    }

    public func cancelAllRequests() async {
        await withCheckedContinuation { continuation in
            session.getAllTasks { tasks in
                for task in tasks {
                    task.cancel()
                }
                continuation.resume()
            }
        }
    }

    public func removeAllCachedResponses() {
        cache.removeAllCachedResponses()
    }

    public func cacheUsage() -> NetworkCacheUsage {
        NetworkCacheUsage(
            currentMemoryBytes: cache.currentMemoryUsage,
            memoryCapacityBytes: cache.memoryCapacity,
            currentDiskBytes: cache.currentDiskUsage,
            diskCapacityBytes: cache.diskCapacity
        )
    }

    private func makeURLRequest(from request: NetworkRequest) -> URLRequest {
        var urlRequest = URLRequest(
            url: request.url,
            cachePolicy: request.cachePolicy.foundationValue
        )
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        if let timeout = request.timeoutSeconds ?? configuration.requestTimeoutSeconds {
            urlRequest.timeoutInterval = TimeInterval(timeout)
        }
        for (name, value) in configuration.defaultHeaders {
            if shouldDiscardHostOverride(name) {
                continue
            }
            let resolvedValue = name.caseInsensitiveCompare("User-Agent") == .orderedSame
                ? userAgentProvider()
                : value
            urlRequest.setValue(resolvedValue, forHTTPHeaderField: name)
        }
        for (name, value) in request.headers {
            if shouldDiscardHostOverride(name) {
                continue
            }
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        if request.headers.keys.allSatisfy({ $0.caseInsensitiveCompare("Cookie") != .orderedSame }),
           let cookieHeader = cookieStore.requestHeader(for: request.url) {
            urlRequest.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return urlRequest
    }

    private func shouldDiscardHostOverride(_ headerName: String) -> Bool {
        !advancedConfiguration.domainFrontingPolicy.allowsExplicitHostHeader(named: headerName)
    }

    private func retryDelay(
        policy: RetryPolicy,
        afterAttempt attempt: Int,
        response: HTTPURLResponse?
    ) -> Double {
        if let response,
           response.statusCode == 429,
           let retryAfter = Self.retryAfterSeconds(response: response, now: Date()) {
            return retryAfter
        }

        let exponent = max(0, attempt - 1)
        let exponential = policy.initialDelaySeconds * pow(2, Double(exponent))
        let capped = min(policy.maximumDelaySeconds, exponential)
        guard capped > 0, policy.jitterRatio > 0 else {
            return capped
        }
        let jitter = Double.random(in: -policy.jitterRatio...policy.jitterRatio)
        return max(0, capped * (1 + jitter))
    }

    private func sleep(seconds: Double) async throws {
        guard seconds > 0 else {
            try Task.checkCancellation()
            return
        }
        try await Task.sleep(for: .seconds(seconds))
    }

    private func logRetry(attempt: Int, statusCode: Int?, delay: Double) {
        var metadata = [
            "attempt": String(attempt),
            "delay_ms": String(Int(delay * 1_000))
        ]
        if let statusCode {
            metadata["status"] = String(statusCode)
        }
        logger.notice("Retrying network request", metadata: metadata)
    }

    private static func stringHeaders(from response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String else {
                continue
            }
            headers[key] = String(describing: value)
        }
        return headers
    }

    private static func retryAfterSeconds(response: HTTPURLResponse, now: Date) -> Double? {
        guard let rawValue = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawValue.isEmpty else {
            return nil
        }
        if let seconds = Double(rawValue) {
            return max(0, seconds)
        }

        let formats = [
            "EEE',' dd MMM yyyy HH':'mm':'ss z",
            "EEEE',' dd-MMM-yy HH':'mm':'ss z",
            "EEE MMM d HH':'mm':'ss yyyy"
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: rawValue) {
                return max(0, date.timeIntervalSince(now))
            }
        }
        return nil
    }

    private static func makeSession(
        configuration: NetworkConfiguration,
        advancedConfiguration: AdvancedNetworkConfiguration,
        cache: URLCache,
        sessionConfiguration: URLSessionConfiguration?
    ) -> URLSession {
        let foundationConfiguration: URLSessionConfiguration
        if let sessionConfiguration,
           let copiedConfiguration = sessionConfiguration.copy() as? URLSessionConfiguration {
            foundationConfiguration = copiedConfiguration
        } else {
            foundationConfiguration = .default
        }
        // CookieStore owns synchronization and cookie exchange explicitly, including redirects.
        // Disabling URLSession's implicit mutations avoids two independent state owners.
        foundationConfiguration.httpCookieStorage = nil
        foundationConfiguration.httpShouldSetCookies = false
        foundationConfiguration.urlCache = cache
        foundationConfiguration.requestCachePolicy = .useProtocolCachePolicy
        foundationConfiguration.httpMaximumConnectionsPerHost = configuration.maximumConnectionsPerHost
        foundationConfiguration.waitsForConnectivity = configuration.waitsForConnectivity
        if let timeout = configuration.requestTimeoutSeconds {
            foundationConfiguration.timeoutIntervalForRequest = TimeInterval(timeout)
        }
        if let timeout = configuration.resourceTimeoutSeconds {
            foundationConfiguration.timeoutIntervalForResource = TimeInterval(timeout)
        }
        advancedConfiguration.proxy.apply(to: foundationConfiguration)
        return URLSession(configuration: foundationConfiguration)
    }
}
