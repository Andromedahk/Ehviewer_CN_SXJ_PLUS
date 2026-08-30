import Foundation

public struct NetworkCookie: Sendable, Equatable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let expiresAt: Date?
    public let isSecure: Bool
    public let isHTTPOnly: Bool

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresAt: Date? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = false
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresAt = expiresAt
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }
}

/// The only unchecked concurrency bridge around Foundation's cookie storage.
///
/// `HTTPCookieStorage` is not annotated `Sendable`. Keeping it private and serializing every
/// access in this smallest possible wrapper lets the rest of the module exchange immutable
/// `NetworkCookie` values instead.
public final class CookieStore: @unchecked Sendable {
    private let storage: HTTPCookieStorage
    private let lock = NSRecursiveLock()

    public init(storage: HTTPCookieStorage = .shared) {
        self.storage = storage
    }

    public func cookies(for url: URL) -> [NetworkCookie] {
        lock.withLock {
            (storage.cookies(for: url) ?? []).map(NetworkCookie.init)
        }
    }

    public func allCookies() -> [NetworkCookie] {
        lock.withLock {
            (storage.cookies ?? []).map(NetworkCookie.init)
        }
    }

    public func cookies(matchingDomains domains: Set<String>) -> [NetworkCookie] {
        let normalizedDomains = Set(domains.map(Self.normalizedDomain))
        return lock.withLock {
            (storage.cookies ?? []).compactMap { cookie in
                normalizedDomains.contains(Self.normalizedDomain(cookie.domain))
                    ? NetworkCookie(cookie)
                    : nil
            }
        }
    }

    @discardableResult
    public func setCookie(_ cookie: NetworkCookie) -> Bool {
        guard let foundationCookie = HTTPCookie(properties: cookie.foundationProperties) else {
            return false
        }
        lock.withLock {
            storage.setCookie(foundationCookie)
        }
        return true
    }

    public func setCookies(from responseHeaders: [String: String], for url: URL) {
        lock.withLock {
            storage.setCookies(
                HTTPCookie.cookies(withResponseHeaderFields: responseHeaders, for: url),
                for: url,
                mainDocumentURL: nil
            )
        }
    }

    public func deleteCookie(named name: String, for url: URL) {
        lock.withLock {
            for cookie in storage.cookies(for: url) ?? [] where cookie.name == name {
                storage.deleteCookie(cookie)
            }
        }
    }

    public func removeAllCookies() {
        lock.withLock {
            for cookie in storage.cookies ?? [] {
                storage.deleteCookie(cookie)
            }
        }
    }

    public func removeCookies(matchingDomains domains: Set<String>) {
        let normalizedDomains = Set(domains.map(Self.normalizedDomain))
        lock.withLock {
            for cookie in storage.cookies ?? [] where
                normalizedDomains.contains(Self.normalizedDomain(cookie.domain)) {
                storage.deleteCookie(cookie)
            }
        }
    }

    /// Atomically replaces cookies belonging to the supplied domains while leaving unrelated
    /// URLSession state untouched.
    @discardableResult
    public func replaceCookies(
        _ cookies: [NetworkCookie],
        matchingDomains domains: Set<String>
    ) -> Bool {
        let normalizedDomains = Set(domains.map(Self.normalizedDomain))
        let foundationCookies = cookies.compactMap(\.foundationCookie)
        guard foundationCookies.count == cookies.count,
              cookies.allSatisfy({
                  normalizedDomains.contains(Self.normalizedDomain($0.domain))
              }) else {
            return false
        }
        lock.withLock {
            for cookie in storage.cookies ?? [] where
                normalizedDomains.contains(Self.normalizedDomain(cookie.domain)) {
                storage.deleteCookie(cookie)
            }
            foundationCookies.forEach(storage.setCookie)
        }
        return true
    }

    public func requestHeader(for url: URL) -> String? {
        lock.withLock {
            let cookies = storage.cookies(for: url) ?? []
            return HTTPCookie.requestHeaderFields(with: cookies)["Cookie"]
        }
    }

    private static func normalizedDomain(_ domain: String) -> String {
        domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }
}

extension NetworkCookie {
    init(_ cookie: HTTPCookie) {
        self.init(
            name: cookie.name,
            value: cookie.value,
            domain: cookie.domain,
            path: cookie.path,
            expiresAt: cookie.expiresDate,
            isSecure: cookie.isSecure,
            isHTTPOnly: cookie.isHTTPOnly
        )
    }

    var foundationCookie: HTTPCookie? {
        HTTPCookie(properties: foundationProperties)
    }

    var foundationProperties: [HTTPCookiePropertyKey: Any] {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path,
            .secure: isSecure ? "TRUE" : "FALSE"
        ]
        if let expiresAt {
            properties[.expires] = expiresAt
        }
        if isHTTPOnly {
            properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        return properties
    }
}
