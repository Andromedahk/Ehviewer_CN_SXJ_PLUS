import Domain
import Foundation
import WebKit

@MainActor
public protocol WebCookieStorage: AnyObject {
    func allCookies() async -> [NetworkCookie]
    func setCookie(_ cookie: NetworkCookie) async
    func deleteCookie(_ cookie: NetworkCookie) async
}

/// The concrete WKHTTPCookieStore adapter. Keeping WebKit behind this boundary makes cookie merge
/// behavior deterministic to test without launching a WebContent process in package-test CI.
@MainActor
public final class WKWebCookieStorage: WebCookieStorage {
    private let store: WKHTTPCookieStore

    public init(_ store: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore) {
        self.store = store
    }

    public func allCookies() async -> [NetworkCookie] {
        let box: FoundationCookieBox = await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: FoundationCookieBox(cookies))
            }
        }
        return box.cookies.map(NetworkCookie.init)
    }

    public func setCookie(_ cookie: NetworkCookie) async {
        guard let cookie = cookie.foundationCookie else { return }
        await withCheckedContinuation { continuation in
            store.setCookie(cookie) { continuation.resume() }
        }
    }

    public func deleteCookie(_ cookie: NetworkCookie) async {
        guard let cookie = cookie.foundationCookie else { return }
        await withCheckedContinuation { continuation in
            store.delete(cookie) { continuation.resume() }
        }
    }
}

/// Bridges the two independent cookie stores used by URLSession and WKWebView. All WebKit access
/// remains on the main actor; URLSession's store is thread-safe through `CookieStore`.
@MainActor
public final class WebCookieSynchronizer {
    private static let identityCookieNames: Set<String> = [
        EHIdentityCookie.memberID,
        EHIdentityCookie.passHash,
        EHIdentityCookie.igneous
    ]

    private let cookieStore: CookieStore

    public init(cookieStore: CookieStore) {
        self.cookieStore = cookieStore
    }

    public func cookies(
        from webCookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore
    ) async -> [NetworkCookie] {
        await cookies(from: WKWebCookieStorage(webCookieStore))
    }

    public func cookies(from storage: any WebCookieStorage) async -> [NetworkCookie] {
        await storage.allCookies().filter(Self.isEHCookie)
    }

    /// Copies the current URLSession session to WebKit. This is used before authenticated web tools
    /// such as UConfig/My Tags and after manual cookie login or restoration.
    public func synchronizeToWebView(
        _ webCookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore
    ) async {
        await synchronizeToWebView(WKWebCookieStorage(webCookieStore))
    }

    public func synchronizeToWebView(_ storage: any WebCookieStorage) async {
        for cookie in cookieStore.cookies(matchingDomains: EHIdentityCookie.domains) {
            await storage.setCookie(cookie)
        }
    }

    /// Imports all first-party E/EX/forum cookies into URLSession. Login completion uses
    /// `AuthenticationSession.signIn(withWebCookies:)` instead so it can validate transactionally.
    @discardableResult
    public func synchronizeFromWebView(
        _ webCookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore
    ) async -> [NetworkCookie] {
        await synchronizeFromWebView(WKWebCookieStorage(webCookieStore))
    }

    @discardableResult
    public func synchronizeFromWebView(
        _ storage: any WebCookieStorage
    ) async -> [NetworkCookie] {
        let webCookies = await cookies(from: storage)
        for cookie in webCookies {
            _ = cookieStore.setCookie(cookie)
        }
        return webCookies
    }

    public func removeEHCookies(
        from webCookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore
    ) async {
        await removeEHCookies(from: WKWebCookieStorage(webCookieStore))
    }

    public func removeEHCookies(from storage: any WebCookieStorage) async {
        for cookie in await storage.allCookies() where Self.isEHCookie(cookie) {
            await storage.deleteCookie(cookie)
        }
    }

    /// Starts a new account login without discarding Cloudflare clearance and other first-party
    /// browser state. Clearing every EH cookie here forces each presentation through a fresh
    /// challenge and can prevent a managed challenge from completing.
    public func removeIdentityCookies(
        from webCookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore
    ) async {
        await removeIdentityCookies(from: WKWebCookieStorage(webCookieStore))
    }

    public func removeIdentityCookies(from storage: any WebCookieStorage) async {
        for cookie in await storage.allCookies()
        where Self.isEHCookie(cookie) && Self.identityCookieNames.contains(cookie.name) {
            await storage.deleteCookie(cookie)
        }
    }

    public func containsIdentityCookies(
        in webCookieStore: WKHTTPCookieStore = WKWebsiteDataStore.default().httpCookieStore
    ) async -> Bool {
        await containsIdentityCookies(in: WKWebCookieStorage(webCookieStore))
    }

    public func containsIdentityCookies(in storage: any WebCookieStorage) async -> Bool {
        let cookies = await cookies(from: storage)
        let names = Set(cookies.map(\.name))
        return names.contains(EHIdentityCookie.memberID)
            && names.contains(EHIdentityCookie.passHash)
    }

    private static func isEHCookie(_ cookie: NetworkCookie) -> Bool {
        let domain = cookie.domain
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        return EHIdentityCookie.domains.contains(domain)
    }
}

/// Coordinates WebView login completion and logout without allowing unvalidated WebKit cookies to
/// overwrite an existing URLSession session.
@MainActor
public final class WebLoginCoordinator {
    public let signInURL: URL

    private let authentication: AuthenticationSession
    private let synchronizer: WebCookieSynchronizer
    private let dataStore: WKWebsiteDataStore
    private let updateUserAgent: @Sendable (String) async -> Void

    public init(
        authentication: AuthenticationSession,
        synchronizer: WebCookieSynchronizer,
        dataStore: WKWebsiteDataStore = .default(),
        updateUserAgent: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.authentication = authentication
        self.synchronizer = synchronizer
        self.dataStore = dataStore
        self.updateUserAgent = updateUserAgent
        signInURL = (try? SiteRouter.url(for: .signIn, site: .eHentai))
            ?? URL(string: "https://forums.e-hentai.org/index.php?act=Login")!
    }

    /// Starts a fresh WebView login while preserving the current URLSession session until a new
    /// session has successfully passed validation.
    public func prepareForLogin(userAgent: String? = nil) async {
        if let userAgent {
            await updateUserAgent(userAgent)
        }
        await synchronizer.removeIdentityCookies(from: dataStore.httpCookieStore)
    }

    public func synchronizeFromSession() async {
        await synchronizer.synchronizeToWebView(dataStore.httpCookieStore)
    }

    /// Returns nil while the user is still on the login form.
    public func completeIfAuthenticated(
        preferredSite: GallerySite = .exHentai
    ) async throws -> AuthenticationSnapshot? {
        guard await synchronizer.containsIdentityCookies(in: dataStore.httpCookieStore) else {
            return nil
        }
        let webCookies = await synchronizer.cookies(from: dataStore.httpCookieStore)
        let snapshot = try await authentication.signIn(
            withWebCookies: webCookies,
            preferredSite: preferredSite
        )
        await synchronizer.synchronizeToWebView(dataStore.httpCookieStore)
        return snapshot
    }

    public func signOut() async throws {
        do {
            try await authentication.signOut()
        } catch {
            await synchronizer.removeEHCookies(from: dataStore.httpCookieStore)
            throw error
        }
        await synchronizer.removeEHCookies(from: dataStore.httpCookieStore)
    }
}

private struct FoundationCookieBox: @unchecked Sendable {
    let cookies: [HTTPCookie]

    init(_ cookies: [HTTPCookie]) {
        self.cookies = cookies
    }
}
