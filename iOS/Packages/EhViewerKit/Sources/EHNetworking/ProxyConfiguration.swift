import Foundation
import Network

public enum NetworkProxyValidationError: Error, Sendable, Equatable {
    case invalidHost
    case invalidPort
    case incompleteCredentials
}

public struct NetworkProxyCredentials: Sendable, Equatable {
    public let username: String
    public let password: String

    public init(username: String, password: String) throws {
        guard !username.isEmpty, !password.isEmpty else {
            throw NetworkProxyValidationError.incompleteCredentials
        }
        self.username = username
        self.password = password
    }
}

public struct NetworkProxyEndpoint: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    public init(host: String, port: Int) throws {
        do {
            self.host = try NetworkHostValidator.normalizedHost(host)
        } catch {
            throw NetworkProxyValidationError.invalidHost
        }
        guard let port = UInt16(exactly: port), port > 0 else {
            throw NetworkProxyValidationError.invalidPort
        }
        self.port = port
    }
}

public enum NetworkProxyConfiguration: Sendable, Equatable {
    case system
    case direct
    case httpConnect(endpoint: NetworkProxyEndpoint, credentials: NetworkProxyCredentials? = nil)
    case socks5(endpoint: NetworkProxyEndpoint, credentials: NetworkProxyCredentials? = nil)

    func apply(to configuration: URLSessionConfiguration) {
        switch self {
        case .system:
            // Preserve the configuration supplied by the composition root, including managed
            // system proxy and PAC settings.
            break
        case .direct:
            configuration.proxyConfigurations = []
            configuration.connectionProxyDictionary = [
                "HTTPEnable": false,
                "HTTPSEnable": false,
                "SOCKSEnable": false,
                "ProxyAutoConfigEnable": false
            ]
        case let .httpConnect(endpoint, credentials):
            configuration.connectionProxyDictionary = nil
            configuration.proxyConfigurations = nativeProxy(
                endpoint: endpoint,
                credentials: credentials,
                kind: .httpConnect
            ).map { [$0] } ?? []
        case let .socks5(endpoint, credentials):
            configuration.connectionProxyDictionary = nil
            configuration.proxyConfigurations = nativeProxy(
                endpoint: endpoint,
                credentials: credentials,
                kind: .socks5
            ).map { [$0] } ?? []
        }
    }

    private enum NativeKind {
        case httpConnect
        case socks5
    }

    private func nativeProxy(
        endpoint: NetworkProxyEndpoint,
        credentials: NetworkProxyCredentials?,
        kind: NativeKind
    ) -> Network.ProxyConfiguration? {
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            return nil
        }
        let nwEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(endpoint.host), port: port)
        let proxy: Network.ProxyConfiguration
        switch kind {
        case .httpConnect:
            proxy = Network.ProxyConfiguration(httpCONNECTProxy: nwEndpoint)
        case .socks5:
            proxy = Network.ProxyConfiguration(socksv5Proxy: nwEndpoint)
        }
        if let credentials {
            proxy.applyCredential(username: credentials.username, password: credentials.password)
        }
        return proxy
    }
}
