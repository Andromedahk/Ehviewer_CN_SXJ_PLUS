import Foundation

public struct HostRule: Sendable, Hashable {
    public let host: String
    public let address: IPAddress

    public init(host: String, address: IPAddress) throws {
        self.host = try NetworkHostValidator.normalizedHost(host)
        self.address = address
    }
}

public enum HostResolutionSource: String, Sendable, Equatable {
    case customHosts
    case builtInHosts
    case dnsOverHTTPS
    case systemDNS
}

public enum HostResolutionFallback: String, Sendable, Equatable {
    case dnsOverHTTPSFailed
}

public struct HostResolutionResult: Sendable, Equatable {
    public let host: String
    public let addresses: [IPAddress]
    public let source: HostResolutionSource
    public let fallback: HostResolutionFallback?

    /// A system-DNS result intentionally contains no IPs: URLSession owns and performs that lookup.
    public var isManagedByURLSession: Bool {
        source == .systemDNS
    }
}

public struct HostResolutionConfiguration: Sendable, Equatable {
    public let customRules: [HostRule]
    public let usesBuiltInEHentaiHosts: Bool
    public let usesBuiltInExHentaiHosts: Bool
    public let dnsOverHTTPS: DoHConfiguration?
    public let fallsBackToSystemDNS: Bool
    public let shufflesAddresses: Bool

    public init() {
        customRules = []
        usesBuiltInEHentaiHosts = false
        usesBuiltInExHentaiHosts = false
        dnsOverHTTPS = nil
        fallsBackToSystemDNS = true
        shufflesAddresses = true
    }

    public init(
        customRules: [HostRule],
        usesBuiltInEHentaiHosts: Bool,
        usesBuiltInExHentaiHosts: Bool,
        dnsOverHTTPS: DoHConfiguration?,
        fallsBackToSystemDNS: Bool = true,
        shufflesAddresses: Bool = true
    ) throws {
        var seenHosts = Set<String>()
        for rule in customRules where !seenHosts.insert(rule.host).inserted {
            throw NetworkAddressValidationError.duplicateHost
        }
        self.customRules = customRules
        self.usesBuiltInEHentaiHosts = usesBuiltInEHentaiHosts
        self.usesBuiltInExHentaiHosts = usesBuiltInExHentaiHosts
        self.dnsOverHTTPS = dnsOverHTTPS
        self.fallsBackToSystemDNS = fallsBackToSystemDNS
        self.shufflesAddresses = shufflesAddresses
    }
}

public enum HostResolutionError: Error, Sendable, Equatable {
    case invalidHost
    case noAddresses
    case dnsOverHTTPSFailed
}

public protocol DNSOverHTTPSResolving: Sendable {
    func resolve(host: String) async throws -> [IPAddress]
}

/// Resolves according to Android's precedence: custom rules, built-in E/EX rules, DoH, system DNS.
/// Static/DoH addresses are currently intended for diagnostics because URLSession has no public
/// API for injecting per-request DNS results while preserving the original HTTPS name and SNI.
public actor HostResolver {
    private let configuration: HostResolutionConfiguration
    private let customHosts: [String: IPAddress]
    private let dnsOverHTTPSResolver: (any DNSOverHTTPSResolving)?

    public init(
        configuration: HostResolutionConfiguration = HostResolutionConfiguration(),
        dnsOverHTTPSResolver: (any DNSOverHTTPSResolving)? = nil
    ) {
        self.configuration = configuration
        customHosts = Dictionary(
            uniqueKeysWithValues: configuration.customRules.map { ($0.host, $0.address) }
        )
        if let dnsOverHTTPSResolver {
            self.dnsOverHTTPSResolver = dnsOverHTTPSResolver
        } else if let dnsConfiguration = configuration.dnsOverHTTPS {
            self.dnsOverHTTPSResolver = DoHResolver(configuration: dnsConfiguration)
        } else {
            self.dnsOverHTTPSResolver = nil
        }
    }

    public func resolve(host rawHost: String) async throws -> HostResolutionResult {
        let host: String
        do {
            host = try NetworkHostValidator.normalizedHost(rawHost)
        } catch {
            throw HostResolutionError.invalidHost
        }

        if let address = customHosts[host] {
            return result(host: host, addresses: [address], source: .customHosts)
        }

        var builtInAddresses: [IPAddress] = []
        if configuration.usesBuiltInEHentaiHosts {
            builtInAddresses += Self.eHentaiHosts[host] ?? []
        }
        if configuration.usesBuiltInExHentaiHosts {
            builtInAddresses += Self.exHentaiHosts[host] ?? []
        }
        if !builtInAddresses.isEmpty {
            return result(host: host, addresses: builtInAddresses, source: .builtInHosts)
        }

        if let dnsOverHTTPSResolver {
            do {
                let addresses = try await dnsOverHTTPSResolver.resolve(host: host)
                guard !addresses.isEmpty else {
                    throw HostResolutionError.noAddresses
                }
                return result(host: host, addresses: addresses, source: .dnsOverHTTPS)
            } catch {
                guard configuration.fallsBackToSystemDNS else {
                    throw HostResolutionError.dnsOverHTTPSFailed
                }
                return HostResolutionResult(
                    host: host,
                    addresses: [],
                    source: .systemDNS,
                    fallback: .dnsOverHTTPSFailed
                )
            }
        }

        guard configuration.fallsBackToSystemDNS else {
            throw HostResolutionError.noAddresses
        }
        return HostResolutionResult(
            host: host,
            addresses: [],
            source: .systemDNS,
            fallback: nil
        )
    }

    private func result(
        host: String,
        addresses: [IPAddress],
        source: HostResolutionSource
    ) -> HostResolutionResult {
        let unique = Array(Set(addresses))
        return HostResolutionResult(
            host: host,
            addresses: configuration.shufflesAddresses ? unique.shuffled() : unique.sorted {
                $0.rawValue < $1.rawValue
            },
            source: source,
            fallback: nil
        )
    }

    public static let eHentaiHosts: [String: [IPAddress]] = makeAddressTable([
        "e-hentai.org": [
            "104.20.18.168", "104.20.19.168", "172.66.132.196", "172.66.140.62",
            "172.67.2.238"
        ],
        "repo.e-hentai.org": ["104.20.18.168", "104.20.19.168", "172.67.2.238"],
        "forums.e-hentai.org": ["172.66.132.196", "172.66.140.62"],
        "upld.e-hentai.org": ["89.149.221.236", "95.211.208.236"],
        "ehgt.org": [
            "109.236.85.28", "62.112.8.21", "89.39.106.43",
            "2a00:7c80:0:123::3a85", "2a00:7c80:0:12d::38a1", "2a00:7c80:0:13b::37a4"
        ],
        "raw.githubusercontent.com": [
            "151.101.0.133", "151.101.64.133", "151.101.128.133", "151.101.192.133"
        ]
    ])

    public static let exHentaiHosts: [String: [IPAddress]] = makeAddressTable([
        "exhentai.org": [
            "178.175.128.251", "178.175.128.252", "178.175.128.253", "178.175.128.254",
            "178.175.129.251", "178.175.129.252", "178.175.129.253", "178.175.129.254",
            "178.175.132.19", "178.175.132.20", "178.175.132.21", "178.175.132.22"
        ],
        "upld.exhentai.org": ["178.175.132.22", "178.175.129.254", "178.175.128.254"],
        "s.exhentai.org": [
            "178.175.129.253", "178.175.129.254", "178.175.128.253", "178.175.128.254",
            "178.175.132.21", "178.175.132.22"
        ]
    ])

    private static func makeAddressTable(
        _ source: [String: [String]]
    ) -> [String: [IPAddress]] {
        source.mapValues { values in
            values.compactMap(IPAddress.init(rawValue:))
        }
    }
}
