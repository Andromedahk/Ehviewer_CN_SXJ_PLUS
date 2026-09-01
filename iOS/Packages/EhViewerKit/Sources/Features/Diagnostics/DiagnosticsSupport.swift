import Domain
import EHNetworking
import Foundation

/// File-backed diagnostics with a small bounded JSONL store. The logger can append synchronously
/// from any module while the settings screen reads and exports a consistent snapshot.
public final class FileDiagnosticStore: DiagnosticLogManaging, @unchecked Sendable {
    private static let maximumLogEntries = 1_000
    private static let maximumParseFailures = 100
    private static let maximumFileBytes = 2 * 1024 * 1024

    private let lock = NSLock()
    private let rootURL: URL
    private let logsURL: URL
    private let parseFailuresURL: URL
    private var savesParseErrorBodies = false

    public init(rootURL: URL, fileManager: FileManager = .default) throws {
        self.rootURL = rootURL.standardizedFileURL
        logsURL = self.rootURL.appendingPathComponent("logs.jsonl", isDirectory: false)
        parseFailuresURL = self.rootURL.appendingPathComponent(
            "parse-failures.jsonl",
            isDirectory: false
        )
        try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
    }

    public static func applicationDefault(fileManager: FileManager = .default) throws -> Self {
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return try Self(
            rootURL: applicationSupport
                .appendingPathComponent("EhViewer/Diagnostics", isDirectory: true),
            fileManager: fileManager
        )
    }

    public func recordLog(_ entry: DiagnosticLogEntry) {
        let redacted = DiagnosticLogEntry(
            timestamp: entry.timestamp,
            level: entry.level,
            message: DiagnosticRedactor.message(entry.message),
            metadata: DiagnosticRedactor.metadata(entry.metadata)
        )
        lock.lock()
        defer { lock.unlock() }
        try? append(redacted, to: logsURL, maximumEntries: Self.maximumLogEntries)
    }

    public func recordParseFailure(
        operation: String,
        requestURL: URL?,
        statusCode: Int?,
        responseHeaders: LogMetadata,
        responseBody: Data?,
        errorDescription: String
    ) {
        lock.lock()
        let shouldSaveBody = savesParseErrorBodies
        lock.unlock()

        let record = ParseFailureRecord(
            operation: operation,
            requestURL: DiagnosticRedactor.url(requestURL),
            statusCode: statusCode,
            responseHeaders: DiagnosticRedactor.metadata(responseHeaders),
            responseBody: shouldSaveBody ? DiagnosticRedactor.body(responseBody) : nil,
            errorDescription: DiagnosticRedactor.message(errorDescription)
        )
        lock.lock()
        defer { lock.unlock() }
        try? append(record, to: parseFailuresURL, maximumEntries: Self.maximumParseFailures)
    }

    public func snapshot() async -> DiagnosticSnapshot {
        withLock {
            DiagnosticSnapshot(
            logs: load(DiagnosticLogEntry.self, from: logsURL),
            parseFailures: load(ParseFailureRecord.self, from: parseFailuresURL)
            )
        }
    }

    public func setSaveParseErrorBodies(_ enabled: Bool) async {
        withLock {
            savesParseErrorBodies = enabled
        }
    }

    public func export(application: AppVersionInfo) async throws -> URL {
        let snapshot = await snapshot()
        let export = DiagnosticExport(
            generatedAt: Date(),
            application: application,
            snapshot: snapshot
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(export)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "EhViewer-Diagnostics-\(formatter.string(from: Date())).json",
            isDirectory: false
        )
        try data.write(to: url, options: [.atomic])
        return url
    }

    public func clear() async throws {
        try withLock {
            for url in [logsURL, parseFailuresURL]
                where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.createDirectory(
                at: rootURL,
                withIntermediateDirectories: true
            )
        }
    }

    private func append<Value: Encodable>(
        _ value: Value,
        to url: URL,
        maximumEntries: Int
    ) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(value)
        line.append(0x0A)

        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: url, options: [.atomic])
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attributes?[.size] as? NSNumber, size.intValue > Self.maximumFileBytes {
            let lines = try String(decoding: Data(contentsOf: url), as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: true)
                .suffix(maximumEntries)
            try Data(lines.joined(separator: "\n").appending("\n").utf8)
                .write(to: url, options: [.atomic])
        }
    }

    private func withLock<Value>(_ body: () throws -> Value) rethrows -> Value {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func load<Value: Decodable>(_ type: Value.Type, from url: URL) -> [Value] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data
            .split(separator: 0x0A, omittingEmptySubsequences: true)
            .compactMap { try? decoder.decode(Value.self, from: Data($0)) }
    }
}

private struct DiagnosticExport: Codable, Sendable {
    let generatedAt: Date
    let application: AppVersionInfo
    let snapshot: DiagnosticSnapshot
}

public actor CacheMaintenanceService: CacheMaintenanceManaging {
    private let networking: EhAPIClient
    private let readerCacheRoots: [URL]

    public init(networking: EhAPIClient, readerCacheRoots: [URL]) {
        self.networking = networking
        self.readerCacheRoots = readerCacheRoots.map(\.standardizedFileURL)
    }

    public func usage() async -> CacheUsage {
        let network = await networking.cacheUsage()
        return CacheUsage(
            networkMemoryBytes: network.currentMemoryBytes,
            networkDiskBytes: network.currentDiskBytes,
            readerDiskBytes: readerCacheRoots.reduce(0) { $0 + directorySize(at: $1) }
        )
    }

    public func clear() async throws -> CacheClearReport {
        let before = await usage()
        await networking.cancelAllRequests()
        await networking.removeAllCachedResponses()
        for root in readerCacheRoots {
            try clearDirectory(at: root)
        }
        let remaining = await usage()
        return CacheClearReport(
            clearedBytes: max(0, before.totalBytes - remaining.totalBytes),
            remaining: remaining
        )
    }

    private func clearDirectory(at root: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        for item in try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            do {
                try fileManager.removeItem(at: item)
            } catch {
                throw AppError.file(.notWritable)
            }
        }
    }

    private func directorySize(at url: URL) -> Int {
        let fileManager = FileManager.default
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
              fileManager.fileExists(atPath: url.path) else {
            return 0
        }
        if values.isDirectory == true {
            return (try? fileManager.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ))?.reduce(0) { $0 + directorySize(at: $1) } ?? 0
        }
        return values.fileSize ?? 0
    }
}

public actor UpdateChecker: VersionChecking {
    private static let githubLatestReleaseURL = URL(
        string: "https://api.github.com/repos/Andromedahk/Ehviewer_CN_SXJ_PLUS/releases/latest"
    )!

    public let appInfo: AppVersionInfo
    private let session: URLSession

    public init(appInfo: AppVersionInfo, session: URLSession = .shared) {
        self.appInfo = appInfo
        self.session = session
    }

    public func check() async throws -> VersionCheckResult {
        switch appInfo.distribution {
        case .testFlight:
            return VersionCheckResult(
                currentVersion: appInfo.version,
                latestVersion: nil,
                state: .managedByTestFlight,
                releaseURL: appInfo.releasesURL
            )
        case .development, .sourceBuild:
            return try await checkGitHubRelease()
        case .appStore:
            return try await checkAppStore()
        }
    }

    private func checkGitHubRelease() async throws -> VersionCheckResult {
        var request = URLRequest(url: Self.githubLatestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("EhViewer/\(appInfo.version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse,
              (200...299).contains(response.statusCode) else {
            throw VersionCheckError.invalidResponse
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let version = Self.normalized(release.tagName)
        return VersionCheckResult(
            currentVersion: appInfo.version,
            latestVersion: version,
            state: VersionNumber.isNewer(version, than: appInfo.version)
                ? .updateAvailable
                : .upToDate,
            title: release.name,
            releaseURL: release.htmlURL
        )
    }

    private func checkAppStore() async throws -> VersionCheckResult {
        guard var components = URLComponents(
            url: URL(string: "https://itunes.apple.com/lookup")!,
            resolvingAgainstBaseURL: false
        ) else {
            throw VersionCheckError.invalidEndpoint
        }
        components.queryItems = [URLQueryItem(name: "bundleId", value: appInfo.bundleIdentifier)]
        guard let url = components.url else { throw VersionCheckError.invalidEndpoint }
        let (data, response) = try await session.data(from: url)
        guard let response = response as? HTTPURLResponse,
              (200...299).contains(response.statusCode) else {
            throw VersionCheckError.invalidResponse
        }
        let lookup = try JSONDecoder().decode(AppStoreLookup.self, from: data)
        guard let result = lookup.results.first else { throw VersionCheckError.noReleaseFound }
        let version = Self.normalized(result.version)
        return VersionCheckResult(
            currentVersion: appInfo.version,
            latestVersion: version,
            state: VersionNumber.isNewer(version, than: appInfo.version)
                ? .updateAvailable
                : .upToDate,
            releaseURL: result.trackViewURL
        )
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^v", with: "", options: [.regularExpression])
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let name: String
        let htmlURL: URL

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case htmlURL = "html_url"
        }
    }

    private struct AppStoreLookup: Decodable {
        let results: [Result]

        struct Result: Decodable {
            let version: String
            let trackViewURL: URL?

            enum CodingKeys: String, CodingKey {
                case version
                case trackViewURL = "trackViewUrl"
            }
        }
    }
}

public enum VersionNumber {
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let candidateComponents = components(candidate)
        let currentComponents = components(current)
        for (candidatePart, currentPart) in zip(candidateComponents, currentComponents) {
            if candidatePart != currentPart {
                return candidatePart > currentPart
            }
        }
        return candidateComponents.count > currentComponents.count
    }

    private static func components(_ value: String) -> [Int] {
        value.split(whereSeparator: { !$0.isNumber }).prefix(4).map { Int($0) ?? 0 }
            .padding(toCount: 4, with: 0)
    }
}

private extension Array where Element == Int {
    func padding(toCount count: Int, with value: Int) -> [Int] {
        self.count >= count ? self : self + Array(repeating: value, count: count - self.count)
    }
}
