import Foundation

struct RedirectSnapshot: Sendable {
    let chain: [URL]
    let exceededMaximum: Bool
    let source: NetworkResponseSource
}

/// URLSession calls task delegates concurrently and Foundation has not annotated the delegate
/// protocol as Sendable. All mutable state is protected by `NSLock`; no Foundation task or
/// response object is retained or passed across isolation boundaries.
final class RequestSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct State {
        var redirects: [URL] = []
        var exceededMaximum = false
        var source: NetworkResponseSource = .unknown
    }

    private let policy: RedirectPolicy
    private let cookieStore: CookieStore
    private let lock = NSLock()
    private var state = State()

    init(policy: RedirectPolicy, cookieStore: CookieStore) {
        self.policy = policy
        self.cookieStore = cookieStore
    }

    func snapshot() -> RedirectSnapshot {
        lock.withLock {
            RedirectSnapshot(
                chain: state.redirects,
                exceededMaximum: state.exceededMaximum,
                source: state.source
            )
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let oldURL = response.url
        let newURL = request.url
        if let oldURL {
            cookieStore.setCookies(from: Self.stringHeaders(response), for: oldURL)
        }

        let shouldFollow = lock.withLock {
            switch policy {
            case .doNotFollow:
                return false
            case let .follow(maximum):
                guard state.redirects.count < max(0, maximum) else {
                    state.exceededMaximum = true
                    return false
                }
            case let .sameOrigin(maximum):
                guard state.redirects.count < max(0, maximum) else {
                    state.exceededMaximum = true
                    return false
                }
                guard Self.isSameOrigin(oldURL, newURL) else {
                    return false
                }
            }

            if let newURL {
                state.redirects.append(newURL)
            }
            return true
        }

        guard shouldFollow else {
            completionHandler(nil)
            return
        }

        var sanitizedRequest = request
        if !Self.isSameOrigin(oldURL, newURL) {
            // Do not copy credentials supplied by the caller to another origin. Destination
            // cookies that legitimately belong to the new host are attached below.
            sanitizedRequest.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitizedRequest.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            sanitizedRequest.setValue(nil, forHTTPHeaderField: "Cookie")
            sanitizedRequest.setValue(nil, forHTTPHeaderField: "Host")
        }
        if let newURL {
            sanitizedRequest.setValue(
                cookieStore.requestHeader(for: newURL),
                forHTTPHeaderField: "Cookie"
            )
        }
        completionHandler(sanitizedRequest)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let fetchType = metrics.transactionMetrics.last?.resourceFetchType
        lock.withLock {
            switch fetchType {
            case .localCache:
                state.source = .localCache
            case .networkLoad, .serverPush:
                state.source = .network
            default:
                state.source = .unknown
            }
        }
    }

    private static func isSameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else {
            return false
        }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && effectivePort(lhs) == effectivePort(rhs)
    }

    private static func stringHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let key = key as? String else {
                continue
            }
            headers[key] = String(describing: value)
        }
        return headers
    }

    private static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port {
            return port
        }
        return switch url.scheme?.lowercased() {
        case "http": 80
        case "https": 443
        default: nil
        }
    }
}
