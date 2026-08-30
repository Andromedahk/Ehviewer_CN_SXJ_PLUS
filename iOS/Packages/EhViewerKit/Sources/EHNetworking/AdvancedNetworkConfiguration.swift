public enum AdvancedNetworkFeatureSupport: String, Sendable, Equatable {
    case supported
    /// Rules can be resolved and health-checked, but URLSession cannot consume the selected IP.
    case diagnosticsOnly
    /// The app deliberately falls back to ordinary HTTPS instead of weakening TLS validation.
    case unsupportedFallbackToDirect
}

public struct AdvancedNetworkCapabilities: Sendable, Equatable {
    public let proxy: AdvancedNetworkFeatureSupport
    public let customHosts: AdvancedNetworkFeatureSupport
    public let dnsOverHTTPS: AdvancedNetworkFeatureSupport
    public let domainFronting: AdvancedNetworkFeatureSupport

    public static let urlSession = AdvancedNetworkCapabilities(
        proxy: .supported,
        customHosts: .diagnosticsOnly,
        dnsOverHTTPS: .diagnosticsOnly,
        domainFronting: .unsupportedFallbackToDirect
    )
}

public struct AdvancedNetworkConfiguration: Sendable, Equatable {
    public let proxy: NetworkProxyConfiguration
    public let hostResolution: HostResolutionConfiguration
    public let domainFronting: DomainFrontingPreference

    public init(
        proxy: NetworkProxyConfiguration = .system,
        hostResolution: HostResolutionConfiguration = HostResolutionConfiguration(),
        domainFronting: DomainFrontingPreference = .disabled
    ) {
        self.proxy = proxy
        self.hostResolution = hostResolution
        self.domainFronting = domainFronting
    }

    public var capabilities: AdvancedNetworkCapabilities {
        .urlSession
    }

    public var domainFrontingPolicy: DomainFrontingPolicy {
        DomainFrontingPolicy(preference: domainFronting)
    }
}
