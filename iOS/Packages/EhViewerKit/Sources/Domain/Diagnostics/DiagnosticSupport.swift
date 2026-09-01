import Foundation

public struct DiagnosticLogEntry: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let level: LogLevel
    public let message: String
    public let metadata: LogMetadata

    public init(
        timestamp: Date = Date(),
        level: LogLevel,
        message: String,
        metadata: LogMetadata = [:]
    ) {
        self.timestamp = timestamp
        self.level = level
        self.message = message
        self.metadata = metadata
    }
}

public struct ParseFailureRecord: Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let operation: String
    public let requestURL: String?
    public let statusCode: Int?
    public let responseHeaders: LogMetadata
    public let responseBody: String?
    public let errorDescription: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        operation: String,
        requestURL: String?,
        statusCode: Int?,
        responseHeaders: LogMetadata,
        responseBody: String?,
        errorDescription: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.operation = operation
        self.requestURL = requestURL
        self.statusCode = statusCode
        self.responseHeaders = responseHeaders
        self.responseBody = responseBody
        self.errorDescription = errorDescription
    }
}

public struct DiagnosticSnapshot: Codable, Equatable, Sendable {
    public let logs: [DiagnosticLogEntry]
    public let parseFailures: [ParseFailureRecord]

    public init(logs: [DiagnosticLogEntry], parseFailures: [ParseFailureRecord]) {
        self.logs = logs
        self.parseFailures = parseFailures
    }
}

public struct CacheUsage: Codable, Equatable, Sendable {
    public let networkMemoryBytes: Int
    public let networkDiskBytes: Int
    public let readerDiskBytes: Int

    public init(networkMemoryBytes: Int, networkDiskBytes: Int, readerDiskBytes: Int) {
        self.networkMemoryBytes = max(0, networkMemoryBytes)
        self.networkDiskBytes = max(0, networkDiskBytes)
        self.readerDiskBytes = max(0, readerDiskBytes)
    }

    public var totalBytes: Int {
        networkMemoryBytes + networkDiskBytes + readerDiskBytes
    }
}

public struct CacheClearReport: Codable, Equatable, Sendable {
    public let clearedBytes: Int
    public let remaining: CacheUsage

    public init(clearedBytes: Int, remaining: CacheUsage) {
        self.clearedBytes = max(0, clearedBytes)
        self.remaining = remaining
    }
}

public enum DistributionChannel: String, Codable, CaseIterable, Sendable {
    case development
    case sourceBuild
    case testFlight
    case appStore

    public var title: String {
        switch self {
        case .development: "Development"
        case .sourceBuild: "源码/登记设备"
        case .testFlight: "TestFlight"
        case .appStore: "App Store"
        }
    }

    public static func detect(bundle: Bundle = .main) -> DistributionChannel {
#if DEBUG
        return .development
#else
        guard let receipt = bundle.appStoreReceiptURL else { return .sourceBuild }
        if receipt.lastPathComponent == "sandboxReceipt" { return .testFlight }
        return .appStore
#endif
    }
}

public struct AppVersionInfo: Codable, Equatable, Sendable {
    public let name: String
    public let version: String
    public let build: String
    public let bundleIdentifier: String
    public let distribution: DistributionChannel
    public let projectURL: URL
    public let releasesURL: URL
    public let issuesURL: URL
    public let authorEmail: String

    public init(
        name: String,
        version: String,
        build: String,
        bundleIdentifier: String,
        distribution: DistributionChannel,
        projectURL: URL,
        releasesURL: URL,
        issuesURL: URL,
        authorEmail: String
    ) {
        self.name = name
        self.version = version
        self.build = build
        self.bundleIdentifier = bundleIdentifier
        self.distribution = distribution
        self.projectURL = projectURL
        self.releasesURL = releasesURL
        self.issuesURL = issuesURL
        self.authorEmail = authorEmail
    }
}

public enum VersionCheckState: String, Codable, Sendable {
    case upToDate
    case updateAvailable
    case managedByTestFlight
}

public struct VersionCheckResult: Codable, Equatable, Sendable {
    public let currentVersion: String
    public let latestVersion: String?
    public let state: VersionCheckState
    public let title: String?
    public let releaseURL: URL?
    public let checkedAt: Date

    public init(
        currentVersion: String,
        latestVersion: String?,
        state: VersionCheckState,
        title: String? = nil,
        releaseURL: URL? = nil,
        checkedAt: Date = Date()
    ) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.state = state
        self.title = title
        self.releaseURL = releaseURL
        self.checkedAt = checkedAt
    }
}

public enum VersionCheckError: Error, Equatable, Sendable {
    case invalidEndpoint
    case invalidResponse
    case noReleaseFound
}

public protocol DiagnosticLogSink: Sendable {
    func recordLog(_ entry: DiagnosticLogEntry)
    func recordParseFailure(
        operation: String,
        requestURL: URL?,
        statusCode: Int?,
        responseHeaders: LogMetadata,
        responseBody: Data?,
        errorDescription: String
    )
}

public struct NoopDiagnosticLogSink: DiagnosticLogSink {
    public init() {}

    public func recordLog(_ entry: DiagnosticLogEntry) {}

    public func recordParseFailure(
        operation: String,
        requestURL: URL?,
        statusCode: Int?,
        responseHeaders: LogMetadata,
        responseBody: Data?,
        errorDescription: String
    ) {}
}

public protocol DiagnosticLogManaging: DiagnosticLogSink {
    func snapshot() async -> DiagnosticSnapshot
    func setSaveParseErrorBodies(_ enabled: Bool) async
    func export(application: AppVersionInfo) async throws -> URL
    func clear() async throws
}

public protocol CacheMaintenanceManaging: Sendable {
    func usage() async -> CacheUsage
    func clear() async throws -> CacheClearReport
}

public protocol VersionChecking: Sendable {
    var appInfo: AppVersionInfo { get }
    func check() async throws -> VersionCheckResult
}

public enum DiagnosticRedactor {
    private static let sensitiveHeaderNames = Set([
        "authorization", "proxy-authorization", "cookie", "set-cookie", "password",
        "token", "apikey", "api-key", "secret"
    ])

    public static func message(_ value: String) -> String {
        redactSecrets(value)
    }

    public static func metadata(_ value: LogMetadata) -> LogMetadata {
        value.reduce(into: [:]) { result, item in
            if sensitiveHeaderNames.contains(item.key.lowercased()) {
                result[item.key] = "<redacted>"
            } else {
                result[item.key] = redactSecrets(item.value)
            }
        }
    }

    public static func url(_ value: URL?) -> String? {
        guard var components = value.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else {
            return value?.scheme == nil ? nil : "<invalid-url>"
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.url?.absoluteString
    }

    public static func body(_ value: Data?, limit: Int = 64 * 1024) -> String? {
        guard let value else { return nil }
        guard let text = String(data: Data(value.prefix(limit)), encoding: .utf8) else {
            return "<binary response: \(value.count) bytes>"
        }
        let suffix = value.count > limit ? "\n<truncated>" : ""
        return redactSecrets(text) + suffix
    }

    private static func redactSecrets(_ value: String) -> String {
        var result = value
        let pattern = #"(?i)(["']?(?:authorization|proxy-authorization|cookie|set-cookie|password|token|apikey|api-key|secret)["']?)(\s*[:=]\s*)(?:"[^"]*"|'[^']*'|[^,\s;}]+)"#
        result = result.replacingOccurrences(
            of: pattern,
            with: "$1$2<redacted>",
            options: .regularExpression
        )
        return result
    }
}
