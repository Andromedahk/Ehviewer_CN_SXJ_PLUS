import Domain
import Foundation

public enum EHIdentityCookie {
    public static let memberID = "ipb_member_id"
    public static let passHash = "ipb_pass_hash"
    public static let igneous = "igneous"
    public static let contentWarning = "nw"

    public static let eHentaiDomain = "e-hentai.org"
    public static let exHentaiDomain = "exhentai.org"
    public static let forumsDomain = "forums.e-hentai.org"
    public static let domains: Set<String> = [
        eHentaiDomain, exHentaiDomain, forumsDomain
    ]
}

public enum AuthenticationSessionError: Error, Equatable, Sendable {
    case invalidMemberID
    case invalidPassHash
    case missingIdentityCookies
    case rejectedBySite(GallerySite)
    case invalidCookie
}

public protocol AuthenticationSiteValidating: Sendable {
    func validateAuthentication(on site: GallerySite) async throws -> SiteAuthenticationResult
    func activate(site: GallerySite) async
}

public extension AuthenticationSiteValidating {
    func activate(site: GallerySite) async {}
}

/// Validates a session against a protected page rather than treating the mere presence of local
/// cookies as proof of authentication.
public struct EHSiteAuthenticationValidator: AuthenticationSiteValidating {
    private let client: EhAPIClient

    public init(client: EhAPIClient) {
        self.client = client
    }

    public func validateAuthentication(
        on site: GallerySite
    ) async throws -> SiteAuthenticationResult {
        let url = try SiteRouter.url(for: .favorites, site: site)
        do {
            let response = try await client.execute(NetworkRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCache,
                retryBehavior: .never
            ))
            let finalURL = response.url ?? url
            if Self.isLoginURL(finalURL) || Self.requiresLogin(response.data) {
                return SiteAuthenticationResult(site: site, status: .requiresLogin)
            }
            if site == .exHentai, Self.isUnavailableExHentaiResponse(response.data) {
                return SiteAuthenticationResult(site: site, status: .unavailable)
            }
            return SiteAuthenticationResult(site: site, status: .authenticated)
        } catch let error as AppError {
            if error == .network(.unauthorized) {
                return SiteAuthenticationResult(
                    site: site,
                    status: site == .exHentai ? .unavailable : .requiresLogin
                )
            }
            throw error
        }
    }

    public func activate(site: GallerySite) async {
        await client.switchSite(to: site)
    }

    private static func isLoginURL(_ url: URL) -> Bool {
        guard url.host?.caseInsensitiveCompare(EHIdentityCookie.forumsDomain) == .orderedSame else {
            return false
        }
        return url.absoluteString.localizedCaseInsensitiveContains("act=Login")
    }

    private static func requiresLogin(_ data: Data) -> Bool {
        guard let body = String(data: data, encoding: .utf8) else { return true }
        return body.localizedCaseInsensitiveContains("This page requires you to log on")
            || body.localizedCaseInsensitiveContains("You must be logged in")
    }

    private static func isUnavailableExHentaiResponse(_ data: Data) -> Bool {
        guard let body = String(data: data, encoding: .utf8) else { return true }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.localizedCaseInsensitiveContains("Sad Panda")
    }
}

public enum IdentityCookieTextParser {
    public static func parse(_ text: String) throws -> IdentityCookies {
        var values: [String: String] = [:]
        let rows = text
            .replacingOccurrences(of: ";", with: "\n")
            .split(whereSeparator: \.isNewline)
        for row in rows {
            let value = String(row).trimmingCharacters(in: .whitespacesAndNewlines)
            let separator = value.firstIndex(of: "=") ?? value.firstIndex(of: ":")
            guard let separator else { continue }
            let name = value[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            let cookieValue = value[value.index(after: separator)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if [
                EHIdentityCookie.memberID,
                EHIdentityCookie.passHash,
                EHIdentityCookie.igneous
            ].contains(name) {
                values[name] = cookieValue
            }
        }
        guard let memberID = values[EHIdentityCookie.memberID],
              let passHash = values[EHIdentityCookie.passHash] else {
            throw AuthenticationSessionError.missingIdentityCookies
        }
        return IdentityCookies(
            memberID: memberID,
            passHash: passHash,
            igneous: values[EHIdentityCookie.igneous]
        )
    }
}

/// Owns the authentication state, runtime cookie transaction and Keychain-backed restoration.
/// Every mutating operation is actor-isolated so concurrent login, restore and logout cannot race.
public actor AuthenticationSession {
    private enum SettingsKey {
        static let selectedSite = "authentication.selected-site"
    }

    private let cookieStore: CookieStore
    private let secureStore: any SecureStore
    private let settingsStore: any SettingsStore
    private let validator: any AuthenticationSiteValidating
    private var snapshotValue = AuthenticationSnapshot(state: .signedOut)

    public init(
        cookieStore: CookieStore,
        secureStore: any SecureStore,
        settingsStore: any SettingsStore,
        validator: any AuthenticationSiteValidating
    ) {
        self.cookieStore = cookieStore
        self.secureStore = secureStore
        self.settingsStore = settingsStore
        self.validator = validator
    }

    public func snapshot() -> AuthenticationSnapshot {
        snapshotValue
    }

    public func identityCookies() -> IdentityCookies? {
        Self.identityCookies(from: cookieStore.cookies(
            matchingDomains: EHIdentityCookie.domains
        ))
    }

    @discardableResult
    public func signIn(
        with identity: IdentityCookies,
        preferredSite: GallerySite = .exHentai
    ) async throws -> AuthenticationSnapshot {
        let normalized = try Self.normalized(identity)
        return try await installAndValidate(
            cookies: Self.cookies(for: normalized),
            identity: normalized,
            preferredSite: preferredSite
        )
    }

    /// Completes a WKWebView login. Identity cookies are expanded to all three Android-compatible
    /// service domains, while other first-party cookies retain their original domain.
    @discardableResult
    public func signIn(
        withWebCookies webCookies: [NetworkCookie],
        preferredSite: GallerySite = .exHentai
    ) async throws -> AuthenticationSnapshot {
        guard let identity = Self.identityCookies(from: webCookies) else {
            throw AuthenticationSessionError.missingIdentityCookies
        }
        let normalized = try Self.normalized(identity)
        var cookies = webCookies.filter {
            EHIdentityCookie.domains.contains(Self.normalizedDomain($0.domain))
                && ($0.expiresAt == nil || $0.expiresAt! > Date())
                && !Self.identityNames.contains($0.name)
        }
        cookies.append(contentsOf: Self.cookies(for: normalized))
        cookies = Self.deduplicated(cookies)
        return try await installAndValidate(
            cookies: cookies,
            identity: normalized,
            preferredSite: preferredSite
        )
    }

    /// Restores identity values from Keychain, reconstructs the URLSession cookie jar and validates
    /// them before exposing a signed-in state. Transient network failures preserve Keychain data and
    /// leave the state as `needsValidation` so a later restore can retry safely.
    @discardableResult
    public func restore() async throws -> AuthenticationSnapshot {
        snapshotValue = AuthenticationSnapshot(
            state: .restoring,
            selectedSite: snapshotValue.selectedSite
        )
        guard let identity = try await persistedIdentity() else {
            cookieStore.removeCookies(matchingDomains: EHIdentityCookie.domains)
            for key in Self.persistenceKeys {
                try await secureStore.removeValue(for: key)
            }
            snapshotValue = AuthenticationSnapshot(state: .signedOut)
            return snapshotValue
        }

        let normalized: IdentityCookies
        do {
            normalized = try Self.normalized(identity)
        } catch {
            try await signOut()
            return snapshotValue
        }
        guard cookieStore.replaceCookies(
            Self.cookies(for: normalized),
            matchingDomains: EHIdentityCookie.domains
        ) else {
            snapshotValue = AuthenticationSnapshot(state: .needsValidation)
            throw AuthenticationSessionError.invalidCookie
        }

        let eHentai: SiteAuthenticationResult
        do {
            eHentai = try await validator.validateAuthentication(on: .eHentai)
        } catch {
            snapshotValue = AuthenticationSnapshot(state: .needsValidation)
            throw error
        }
        guard eHentai.status == .authenticated else {
            try await signOut()
            return snapshotValue
        }
        let exHentai = await validateExHentai()
        let storedSiteValue = await settingsStore.integer(
            forKey: SettingsKey.selectedSite,
            defaultValue: GallerySite.eHentai.rawValue
        )
        let preferredSite = GallerySite(rawValue: storedSiteValue) ?? .eHentai
        let selectedSite = Self.selectSite(
            preferred: preferredSite,
            exHentai: exHentai
        )
        await validator.activate(site: selectedSite)
        snapshotValue = AuthenticationSnapshot(
            state: .signedIn,
            selectedSite: selectedSite,
            eHentai: eHentai,
            exHentai: exHentai
        )
        return snapshotValue
    }

    public func selectSite(_ site: GallerySite) async throws {
        guard snapshotValue.state == .signedIn else {
            throw AppError.authentication(.required)
        }
        if site == .exHentai, snapshotValue.exHentai?.status != .authenticated {
            throw AuthenticationSessionError.rejectedBySite(.exHentai)
        }
        await validator.activate(site: site)
        await settingsStore.set(site.rawValue, forKey: SettingsKey.selectedSite)
        snapshotValue = AuthenticationSnapshot(
            state: .signedIn,
            selectedSite: site,
            eHentai: snapshotValue.eHentai,
            exHentai: snapshotValue.exHentai
        )
    }

    public func signOut() async throws {
        cookieStore.removeCookies(matchingDomains: EHIdentityCookie.domains)
        snapshotValue = AuthenticationSnapshot(state: .signedOut)
        var firstError: (any Error)?
        for key in Self.persistenceKeys {
            do {
                try await secureStore.removeValue(for: key)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        await settingsStore.removeValue(forKey: SettingsKey.selectedSite)
        await validator.activate(site: .eHentai)
        if let firstError { throw firstError }
    }

    private func installAndValidate(
        cookies: [NetworkCookie],
        identity: IdentityCookies,
        preferredSite: GallerySite
    ) async throws -> AuthenticationSnapshot {
        let previousCookies = cookieStore.cookies(matchingDomains: EHIdentityCookie.domains)
        let previousSnapshot = snapshotValue
        guard cookieStore.replaceCookies(
            cookies,
            matchingDomains: EHIdentityCookie.domains
        ) else {
            throw AuthenticationSessionError.invalidCookie
        }

        let eHentai: SiteAuthenticationResult
        do {
            eHentai = try await validator.validateAuthentication(on: .eHentai)
        } catch {
            _ = cookieStore.replaceCookies(
                previousCookies,
                matchingDomains: EHIdentityCookie.domains
            )
            snapshotValue = previousSnapshot
            throw error
        }
        guard eHentai.status == .authenticated else {
            _ = cookieStore.replaceCookies(
                previousCookies,
                matchingDomains: EHIdentityCookie.domains
            )
            snapshotValue = previousSnapshot
            throw AuthenticationSessionError.rejectedBySite(.eHentai)
        }

        let exHentai = await validateExHentai()
        let selectedSite = Self.selectSite(preferred: preferredSite, exHentai: exHentai)
        do {
            try await persist(identity)
        } catch {
            _ = cookieStore.replaceCookies(
                previousCookies,
                matchingDomains: EHIdentityCookie.domains
            )
            snapshotValue = previousSnapshot
            throw error
        }
        await settingsStore.set(selectedSite.rawValue, forKey: SettingsKey.selectedSite)
        await validator.activate(site: selectedSite)
        snapshotValue = AuthenticationSnapshot(
            state: .signedIn,
            selectedSite: selectedSite,
            eHentai: eHentai,
            exHentai: exHentai
        )
        return snapshotValue
    }

    private func validateExHentai() async -> SiteAuthenticationResult {
        do {
            return try await validator.validateAuthentication(on: .exHentai)
        } catch {
            return SiteAuthenticationResult(site: .exHentai, status: .unavailable)
        }
    }

    private func persistedIdentity() async throws -> IdentityCookies? {
        let memberID = try await secureStore.string(for: Self.memberIDKey)
        let passHash = try await secureStore.string(for: Self.passHashKey)
        let igneous = try await secureStore.string(for: Self.igneousKey)
        guard let memberID, let passHash else { return nil }
        return IdentityCookies(memberID: memberID, passHash: passHash, igneous: igneous)
    }

    private func persist(_ identity: IdentityCookies) async throws {
        let replacements: [(SecureStorageKey, String?)] = [
            (Self.memberIDKey, identity.memberID),
            (Self.passHashKey, identity.passHash),
            (Self.igneousKey, identity.igneous)
        ]
        var previous: [(SecureStorageKey, String?)] = []
        for (key, _) in replacements {
            previous.append((key, try await secureStore.string(for: key)))
        }
        do {
            for (key, value) in replacements {
                if let value {
                    try await secureStore.set(value, for: key)
                } else {
                    try await secureStore.removeValue(for: key)
                }
            }
        } catch {
            for (key, value) in previous {
                if let value {
                    try? await secureStore.set(value, for: key)
                } else {
                    try? await secureStore.removeValue(for: key)
                }
            }
            throw error
        }
    }

    private static func normalized(_ identity: IdentityCookies) throws -> IdentityCookies {
        let memberID = identity.memberID.trimmingCharacters(in: .whitespacesAndNewlines)
        let passHash = identity.passHash.trimmingCharacters(in: .whitespacesAndNewlines)
        let igneous = identity.igneous?
            .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard !memberID.isEmpty, memberID.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
            throw AuthenticationSessionError.invalidMemberID
        }
        guard passHash.utf8.count == 32,
              passHash.utf8.allSatisfy({
                  ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 122)
              }) else {
            throw AuthenticationSessionError.invalidPassHash
        }
        return IdentityCookies(memberID: memberID, passHash: passHash, igneous: igneous)
    }

    private static func cookies(for identity: IdentityCookies) -> [NetworkCookie] {
        var cookies: [NetworkCookie] = []
        for domain in EHIdentityCookie.domains {
            cookies.append(NetworkCookie(
                name: EHIdentityCookie.memberID,
                value: identity.memberID,
                domain: domain,
                expiresAt: .distantFuture,
                isSecure: true,
                isHTTPOnly: true
            ))
            cookies.append(NetworkCookie(
                name: EHIdentityCookie.passHash,
                value: identity.passHash,
                domain: domain,
                expiresAt: .distantFuture,
                isSecure: true,
                isHTTPOnly: true
            ))
            if let igneous = identity.igneous {
                cookies.append(NetworkCookie(
                    name: EHIdentityCookie.igneous,
                    value: igneous,
                    domain: domain,
                    expiresAt: .distantFuture,
                    isSecure: true,
                    isHTTPOnly: true
                ))
            }
        }
        cookies.append(NetworkCookie(
            name: EHIdentityCookie.contentWarning,
            value: "1",
            domain: EHIdentityCookie.eHentaiDomain,
            expiresAt: .distantFuture,
            isSecure: true
        ))
        return cookies
    }

    private static func identityCookies(from cookies: [NetworkCookie]) -> IdentityCookies? {
        func value(named name: String) -> String? {
            for preferredDomain in [
                EHIdentityCookie.eHentaiDomain,
                EHIdentityCookie.forumsDomain,
                EHIdentityCookie.exHentaiDomain
            ] {
                if let value = cookies.last(where: {
                    $0.name == name && normalizedDomain($0.domain) == preferredDomain
                })?.value.nilIfEmpty {
                    return value
                }
            }
            return cookies.last(where: { $0.name == name })?.value.nilIfEmpty
        }
        guard let memberID = value(named: EHIdentityCookie.memberID),
              let passHash = value(named: EHIdentityCookie.passHash) else {
            return nil
        }
        return IdentityCookies(
            memberID: memberID,
            passHash: passHash,
            igneous: value(named: EHIdentityCookie.igneous)
        )
    }

    private static func deduplicated(_ cookies: [NetworkCookie]) -> [NetworkCookie] {
        var order: [CookieIdentifier] = []
        var values: [CookieIdentifier: NetworkCookie] = [:]
        for cookie in cookies {
            let identifier = CookieIdentifier(cookie)
            if values[identifier] == nil { order.append(identifier) }
            values[identifier] = cookie
        }
        return order.compactMap { values[$0] }
    }

    private static func selectSite(
        preferred: GallerySite,
        exHentai: SiteAuthenticationResult
    ) -> GallerySite {
        preferred == .exHentai && exHentai.status == .authenticated ? .exHentai : .eHentai
    }

    private static func normalizedDomain(_ domain: String) -> String {
        domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }

    private static let identityNames: Set<String> = [
        EHIdentityCookie.memberID, EHIdentityCookie.passHash, EHIdentityCookie.igneous
    ]
    private static let memberIDKey = SecureStorageKey.cookie(
        domain: EHIdentityCookie.eHentaiDomain,
        name: EHIdentityCookie.memberID
    )
    private static let passHashKey = SecureStorageKey.cookie(
        domain: EHIdentityCookie.eHentaiDomain,
        name: EHIdentityCookie.passHash
    )
    private static let igneousKey = SecureStorageKey.cookie(
        domain: EHIdentityCookie.eHentaiDomain,
        name: EHIdentityCookie.igneous
    )
    private static let persistenceKeys = [memberIDKey, passHashKey, igneousKey]
}

private struct CookieIdentifier: Hashable {
    let name: String
    let domain: String
    let path: String

    init(_ cookie: NetworkCookie) {
        name = cookie.name
        domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        path = cookie.path
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
