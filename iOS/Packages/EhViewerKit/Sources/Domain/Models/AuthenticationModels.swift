public enum AuthenticationState: String, Codable, Equatable, Sendable {
    case signedOut
    case restoring
    case signedIn
    case needsValidation
}

public enum SiteAuthenticationStatus: String, Codable, Equatable, Sendable {
    case authenticated
    case requiresLogin
    case unavailable
}

public struct SiteAuthenticationResult: Codable, Equatable, Sendable {
    public let site: GallerySite
    public let status: SiteAuthenticationStatus

    public init(site: GallerySite, status: SiteAuthenticationStatus) {
        self.site = site
        self.status = status
    }
}

public struct AuthenticationSnapshot: Codable, Equatable, Sendable {
    public let state: AuthenticationState
    public let selectedSite: GallerySite
    public let eHentai: SiteAuthenticationResult?
    public let exHentai: SiteAuthenticationResult?

    public init(
        state: AuthenticationState,
        selectedSite: GallerySite = .eHentai,
        eHentai: SiteAuthenticationResult? = nil,
        exHentai: SiteAuthenticationResult? = nil
    ) {
        self.state = state
        self.selectedSite = selectedSite
        self.eHentai = eHentai
        self.exHentai = exHentai
    }

    public var isSignedIn: Bool { state == .signedIn }
}

/// The three identity values accepted by E-Hentai's cookie login. These values are intentionally
/// not `Codable`: persistence must go through `SecureStore`, never ordinary preferences.
public struct IdentityCookies: Equatable, Sendable {
    public let memberID: String
    public let passHash: String
    public let igneous: String?

    public init(memberID: String, passHash: String, igneous: String? = nil) {
        self.memberID = memberID
        self.passHash = passHash
        self.igneous = igneous
    }
}
