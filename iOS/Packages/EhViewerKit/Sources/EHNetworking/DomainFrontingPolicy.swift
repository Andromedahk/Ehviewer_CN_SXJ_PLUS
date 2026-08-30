import Foundation

public enum DomainFrontingPreference: String, Codable, Sendable, Equatable {
    case disabled
    case enabled
}

public enum DomainFrontingDisposition: String, Sendable, Equatable {
    case disabled
    case unsupportedFallbackToDirect
}

/// URLSession does not expose a supported way to connect to one HTTPS name while independently
/// controlling the TLS SNI/verification name. This policy therefore never rewrites the URL or
/// Host header and reports the requested setting as an explicit ordinary-HTTPS fallback.
public struct DomainFrontingPolicy: Sendable, Equatable {
    public let preference: DomainFrontingPreference

    public init(preference: DomainFrontingPreference) {
        self.preference = preference
    }

    public var disposition: DomainFrontingDisposition {
        preference == .enabled ? .unsupportedFallbackToDirect : .disabled
    }

    func allowsExplicitHostHeader(named headerName: String) -> Bool {
        preference == .disabled || headerName.caseInsensitiveCompare("Host") != .orderedSame
    }
}
