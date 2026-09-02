import Domain
import Foundation
import XCTest
@testable import EHNetworking

final class AuthenticationSessionTests: XCTestCase {
    private let validHash = String(repeating: "a", count: 32)

    func testCookieTextParserAcceptsInspectorAndHeaderFormats() throws {
        let lines = try IdentityCookieTextParser.parse("""
            ipb_member_id: 6254716
            ipb_pass_hash: \(validHash)
            igneous: panda-token
            """)
        XCTAssertEqual(
            lines,
            IdentityCookies(
                memberID: "6254716",
                passHash: validHash,
                igneous: "panda-token"
            )
        )

        let header = try IdentityCookieTextParser.parse(
            "ipb_member_id=42; ipb_pass_hash=\(validHash); nw=1"
        )
        XCTAssertEqual(header.memberID, "42")
        XCTAssertNil(header.igneous)
        XCTAssertThrowsError(try IdentityCookieTextParser.parse("igneous=only")) {
            XCTAssertEqual(
                $0 as? AuthenticationSessionError,
                .missingIdentityCookies
            )
        }
    }

    func testCookieLoginReplicatesIdentityValidatesSitesAndPersistsSecurely() async throws {
        let cookieStore = makeCookieStore()
        let secureStore = MemorySecureStore()
        let settingsStore = MemorySettingsStore()
        let validator = StubAuthenticationValidator(
            eHentai: .authenticated,
            exHentai: .unavailable
        )
        let session = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: secureStore,
            settingsStore: settingsStore,
            validator: validator
        )

        let snapshot = try await session.signIn(
            with: IdentityCookies(
                memberID: "6254716",
                passHash: validHash,
                igneous: "panda-token"
            ),
            preferredSite: .exHentai
        )

        XCTAssertTrue(snapshot.isSignedIn)
        XCTAssertEqual(snapshot.selectedSite, .eHentai)
        XCTAssertEqual(snapshot.eHentai?.status, .authenticated)
        XCTAssertEqual(snapshot.exHentai?.status, .unavailable)
        for domain in EHIdentityCookie.domains {
            let url = try XCTUnwrap(URL(string: "https://\(domain)/"))
            let names = Set(cookieStore.cookies(for: url).map(\.name))
            XCTAssertTrue(names.contains(EHIdentityCookie.memberID), domain)
            XCTAssertTrue(names.contains(EHIdentityCookie.passHash), domain)
            XCTAssertTrue(names.contains(EHIdentityCookie.igneous), domain)
        }
        let eURL = try XCTUnwrap(URL(string: "https://e-hentai.org/"))
        XCTAssertEqual(
            cookieStore.cookies(for: eURL).first(where: {
                $0.name == EHIdentityCookie.contentWarning
            })?.value,
            "1"
        )
        let persistedMemberID = await secureStore.string(for: memberIDKey)
        let persistedPassHash = await secureStore.string(for: passHashKey)
        let activatedSite = await validator.activatedSite()
        XCTAssertEqual(persistedMemberID, "6254716")
        XCTAssertEqual(persistedPassHash, validHash)
        XCTAssertEqual(activatedSite, .eHentai)
    }

    func testRejectedCookieLoginRestoresPreviousRuntimeAndKeychainSession() async throws {
        let cookieStore = makeCookieStore()
        let secureStore = MemorySecureStore()
        let settingsStore = MemorySettingsStore()
        let validator = StubAuthenticationValidator(
            eHentai: .authenticated,
            exHentai: .authenticated
        )
        let session = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: secureStore,
            settingsStore: settingsStore,
            validator: validator
        )
        let oldHash = String(repeating: "b", count: 32)
        _ = try await session.signIn(with: IdentityCookies(
            memberID: "99",
            passHash: oldHash,
            igneous: "old-token"
        ))
        await validator.set(eHentai: .requiresLogin, exHentai: .unavailable)

        do {
            _ = try await session.signIn(with: IdentityCookies(
                memberID: "100",
                passHash: validHash,
                igneous: "new-token"
            ))
            XCTFail("Expected site rejection")
        } catch let error as AuthenticationSessionError {
            XCTAssertEqual(error, .rejectedBySite(.eHentai))
        }

        let restoredIdentity = await session.identityCookies()
        let persistedMemberID = await secureStore.string(for: memberIDKey)
        let persistedPassHash = await secureStore.string(for: passHashKey)
        let restoredSnapshot = await session.snapshot()
        XCTAssertEqual(restoredIdentity?.memberID, "99")
        XCTAssertEqual(persistedMemberID, "99")
        XCTAssertEqual(persistedPassHash, oldHash)
        XCTAssertTrue(restoredSnapshot.isSignedIn)
    }

    func testRestoreRehydratesCookiesValidatesAndRestoresSelectedSite() async throws {
        let secureStore = MemorySecureStore()
        await secureStore.set("6254716", for: memberIDKey)
        await secureStore.set(validHash, for: passHashKey)
        await secureStore.set("panda-token", for: igneousKey)
        let settingsStore = MemorySettingsStore()
        await settingsStore.set(
            GallerySite.exHentai.rawValue,
            forKey: "authentication.selected-site"
        )
        let cookieStore = makeCookieStore()
        let validator = StubAuthenticationValidator(
            eHentai: .authenticated,
            exHentai: .authenticated
        )
        let session = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: secureStore,
            settingsStore: settingsStore,
            validator: validator
        )

        let snapshot = try await session.restore()

        XCTAssertTrue(snapshot.isSignedIn)
        XCTAssertEqual(snapshot.selectedSite, .exHentai)
        let activatedSite = await validator.activatedSite()
        let restoredIdentity = await session.identityCookies()
        XCTAssertEqual(activatedSite, .exHentai)
        XCTAssertEqual(restoredIdentity?.igneous, "panda-token")
    }

    func testReliabilityExpiredCookieSignsOutAndClearsPersistedIdentity() async throws {
        let cookieStore = makeCookieStore()
        let secureStore = MemorySecureStore()
        let settingsStore = MemorySettingsStore()
        let validator = StubAuthenticationValidator(
            eHentai: .authenticated,
            exHentai: .authenticated
        )
        let session = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: secureStore,
            settingsStore: settingsStore,
            validator: validator
        )
        _ = try await session.signIn(with: IdentityCookies(
            memberID: "6254716",
            passHash: validHash,
            igneous: "expired-token"
        ))
        await validator.set(eHentai: .requiresLogin, exHentai: .unavailable)

        let restored = try await session.restore()
        let restoredIdentity = await session.identityCookies()
        let persistedMemberID = await secureStore.string(for: memberIDKey)
        let persistedPassHash = await secureStore.string(for: passHashKey)

        XCTAssertEqual(restored.state, .signedOut)
        XCTAssertNil(restoredIdentity)
        XCTAssertNil(persistedMemberID)
        XCTAssertNil(persistedPassHash)
        XCTAssertTrue(cookieStore.cookies(matchingDomains: EHIdentityCookie.domains).isEmpty)
    }

    func testWebCookiesAreValidatedBeforeReplacingSessionAndExpandedAcrossDomains() async throws {
        let cookieStore = makeCookieStore()
        let session = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: MemorySecureStore(),
            settingsStore: MemorySettingsStore(),
            validator: StubAuthenticationValidator(
                eHentai: .authenticated,
                exHentai: .authenticated
            )
        )
        let webCookies = [
            NetworkCookie(
                name: EHIdentityCookie.memberID,
                value: "6254716",
                domain: ".e-hentai.org"
            ),
            NetworkCookie(
                name: EHIdentityCookie.passHash,
                value: validHash,
                domain: ".e-hentai.org"
            ),
            NetworkCookie(name: "sk", value: "csrf", domain: ".e-hentai.org")
        ]

        let snapshot = try await session.signIn(withWebCookies: webCookies)

        XCTAssertEqual(snapshot.selectedSite, .exHentai)
        for domain in EHIdentityCookie.domains {
            let url = try XCTUnwrap(URL(string: "https://\(domain)/"))
            XCTAssertTrue(cookieStore.cookies(for: url).contains {
                $0.name == EHIdentityCookie.memberID
            })
        }
        let exURL = try XCTUnwrap(URL(string: "https://exhentai.org/"))
        XCTAssertFalse(cookieStore.cookies(for: exURL).contains { $0.name == "sk" })
    }

    func testSignOutClearsEHRuntimeKeychainAndSelectionButPreservesUnrelatedCookies() async throws {
        let cookieStore = makeCookieStore()
        _ = cookieStore.setCookie(NetworkCookie(
            name: "other",
            value: "keep",
            domain: "example.test"
        ))
        let secureStore = MemorySecureStore()
        let settingsStore = MemorySettingsStore()
        let validator = StubAuthenticationValidator(
            eHentai: .authenticated,
            exHentai: .authenticated
        )
        let session = AuthenticationSession(
            cookieStore: cookieStore,
            secureStore: secureStore,
            settingsStore: settingsStore,
            validator: validator
        )
        _ = try await session.signIn(with: IdentityCookies(
            memberID: "6254716",
            passHash: validHash,
            igneous: "panda-token"
        ))

        try await session.signOut()

        let signedOutSnapshot = await session.snapshot()
        XCTAssertEqual(signedOutSnapshot.state, .signedOut)
        XCTAssertTrue(cookieStore.cookies(
            matchingDomains: EHIdentityCookie.domains
        ).isEmpty)
        let otherURL = try XCTUnwrap(URL(string: "https://example.test/"))
        XCTAssertEqual(cookieStore.cookies(for: otherURL).first?.value, "keep")
        let persistedMemberID = await secureStore.string(for: memberIDKey)
        let persistedPassHash = await secureStore.string(for: passHashKey)
        let persistedIgneous = await secureStore.string(for: igneousKey)
        let activatedSite = await validator.activatedSite()
        XCTAssertNil(persistedMemberID)
        XCTAssertNil(persistedPassHash)
        XCTAssertNil(persistedIgneous)
        XCTAssertEqual(activatedSite, .eHentai)
    }

    @MainActor
    func testWKWebViewAndURLSessionCookieSynchronizationIsBidirectional() async throws {
        let cookieStore = makeCookieStore()
        _ = cookieStore.setCookie(NetworkCookie(
            name: EHIdentityCookie.memberID,
            value: "6254716",
            domain: EHIdentityCookie.eHentaiDomain,
            expiresAt: .distantFuture
        ))
        let webStorage = MemoryWebCookieStorage()
        let synchronizer = WebCookieSynchronizer(cookieStore: cookieStore)

        await synchronizer.synchronizeToWebView(webStorage)
        let hasOnlyMemberID = await synchronizer.containsIdentityCookies(
            in: webStorage
        )
        XCTAssertFalse(hasOnlyMemberID)
        await webStorage.setCookie(NetworkCookie(
            name: EHIdentityCookie.passHash,
            value: validHash,
            domain: EHIdentityCookie.eHentaiDomain
        ))
        let hasIdentity = await synchronizer.containsIdentityCookies(
            in: webStorage
        )
        XCTAssertTrue(hasIdentity)

        cookieStore.removeCookies(matchingDomains: EHIdentityCookie.domains)
        let imported = await synchronizer.synchronizeFromWebView(
            webStorage
        )
        XCTAssertEqual(Set(imported.map(\.name)), Set([
            EHIdentityCookie.memberID, EHIdentityCookie.passHash
        ]))
        XCTAssertEqual(cookieStore.cookies(
            matchingDomains: EHIdentityCookie.domains
        ).count, 2)

        await synchronizer.removeEHCookies(from: webStorage)
        let remainingWebCookies = await synchronizer.cookies(
            from: webStorage
        )
        XCTAssertTrue(remainingWebCookies.isEmpty)
    }

    @MainActor
    func testStartingWebLoginPreservesCloudflareClearanceButRemovesIdentity() async {
        let webStorage = MemoryWebCookieStorage()
        let synchronizer = WebCookieSynchronizer(cookieStore: makeCookieStore())
        await webStorage.setCookie(NetworkCookie(
            name: EHIdentityCookie.memberID,
            value: "6254716",
            domain: EHIdentityCookie.eHentaiDomain
        ))
        await webStorage.setCookie(NetworkCookie(
            name: EHIdentityCookie.passHash,
            value: validHash,
            domain: EHIdentityCookie.forumsDomain
        ))
        await webStorage.setCookie(NetworkCookie(
            name: "cf_clearance",
            value: "keep-clearance",
            domain: EHIdentityCookie.eHentaiDomain
        ))

        await synchronizer.removeIdentityCookies(from: webStorage)

        let remaining = await synchronizer.cookies(from: webStorage)
        XCTAssertEqual(remaining.map(\.name), ["cf_clearance"])
        XCTAssertEqual(remaining.first?.value, "keep-clearance")
    }

    private func makeCookieStore() -> CookieStore {
        let storage = HTTPCookieStorage.sharedCookieStorage(
            forGroupContainerIdentifier: "ehviewer-auth-tests-\(UUID().uuidString)"
        )
        let store = CookieStore(storage: storage)
        store.removeAllCookies()
        return store
    }

    private var memberIDKey: SecureStorageKey {
        .cookie(
            domain: EHIdentityCookie.eHentaiDomain,
            name: EHIdentityCookie.memberID
        )
    }

    private var passHashKey: SecureStorageKey {
        .cookie(
            domain: EHIdentityCookie.eHentaiDomain,
            name: EHIdentityCookie.passHash
        )
    }

    private var igneousKey: SecureStorageKey {
        .cookie(
            domain: EHIdentityCookie.eHentaiDomain,
            name: EHIdentityCookie.igneous
        )
    }
}

private actor StubAuthenticationValidator: AuthenticationSiteValidating {
    private var eHentaiStatus: SiteAuthenticationStatus
    private var exHentaiStatus: SiteAuthenticationStatus
    private var selectedSite: GallerySite?

    init(eHentai: SiteAuthenticationStatus, exHentai: SiteAuthenticationStatus) {
        eHentaiStatus = eHentai
        exHentaiStatus = exHentai
    }

    func validateAuthentication(on site: GallerySite) -> SiteAuthenticationResult {
        SiteAuthenticationResult(
            site: site,
            status: site == .eHentai ? eHentaiStatus : exHentaiStatus
        )
    }

    func activate(site: GallerySite) {
        selectedSite = site
    }

    func set(eHentai: SiteAuthenticationStatus, exHentai: SiteAuthenticationStatus) {
        eHentaiStatus = eHentai
        exHentaiStatus = exHentai
    }

    func activatedSite() -> GallerySite? {
        selectedSite
    }
}

private actor MemorySecureStore: SecureStore {
    private var values: [SecureStorageKey: String] = [:]

    func string(for key: SecureStorageKey) -> String? { values[key] }
    func set(_ value: String, for key: SecureStorageKey) { values[key] = value }
    func removeValue(for key: SecureStorageKey) { values.removeValue(forKey: key) }
    func containsValue(for key: SecureStorageKey) -> Bool { values[key] != nil }
}

private actor MemorySettingsStore: SettingsStore {
    private var values: [String: AnySendableValue] = [:]

    func bool(forKey key: String, defaultValue: Bool) -> Bool {
        if case let .bool(value) = values[key] { return value }
        return defaultValue
    }

    func integer(forKey key: String, defaultValue: Int) -> Int {
        if case let .integer(value) = values[key] { return value }
        return defaultValue
    }

    func double(forKey key: String, defaultValue: Double) -> Double {
        if case let .double(value) = values[key] { return value }
        return defaultValue
    }

    func string(forKey key: String, defaultValue: String?) -> String? {
        if case let .string(value) = values[key] { return value }
        return defaultValue
    }

    func set(_ value: Bool, forKey key: String) { values[key] = .bool(value) }
    func set(_ value: Int, forKey key: String) { values[key] = .integer(value) }
    func set(_ value: Double, forKey key: String) { values[key] = .double(value) }

    func set(_ value: String?, forKey key: String) {
        if let value {
            values[key] = .string(value)
        } else {
            values.removeValue(forKey: key)
        }
    }

    func removeValue(forKey key: String) { values.removeValue(forKey: key) }
    func containsValue(forKey key: String) -> Bool { values[key] != nil }
}

private enum AnySendableValue: Sendable {
    case bool(Bool)
    case integer(Int)
    case double(Double)
    case string(String)
}

@MainActor
private final class MemoryWebCookieStorage: WebCookieStorage {
    private var cookies: [CookieKey: NetworkCookie] = [:]

    func allCookies() async -> [NetworkCookie] {
        Array(cookies.values)
    }

    func setCookie(_ cookie: NetworkCookie) async {
        cookies[CookieKey(cookie)] = cookie
    }

    func deleteCookie(_ cookie: NetworkCookie) async {
        cookies.removeValue(forKey: CookieKey(cookie))
    }
}

private struct CookieKey: Hashable {
    let name: String
    let domain: String
    let path: String

    init(_ cookie: NetworkCookie) {
        name = cookie.name
        domain = cookie.domain
        path = cookie.path
    }
}
