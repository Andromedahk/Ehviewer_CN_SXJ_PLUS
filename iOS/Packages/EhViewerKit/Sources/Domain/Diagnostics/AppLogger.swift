/// The logging boundary shared by all modules.
///
/// Implementations belong to the composition root. Domain code only knows
/// about levels and redacted, string-based metadata.
public enum LogLevel: String, CaseIterable, Codable, Sendable {
    case trace
    case debug
    case info
    case notice
    case warning
    case error
    case critical
}

public typealias LogMetadata = [String: String]

public protocol AppLogger: Sendable {
    func log(_ level: LogLevel, _ message: String, metadata: LogMetadata)
}

public extension AppLogger {
    func trace(_ message: String, metadata: LogMetadata = [:]) {
        log(.trace, message, metadata: metadata)
    }

    func debug(_ message: String, metadata: LogMetadata = [:]) {
        log(.debug, message, metadata: metadata)
    }

    func info(_ message: String, metadata: LogMetadata = [:]) {
        log(.info, message, metadata: metadata)
    }

    func notice(_ message: String, metadata: LogMetadata = [:]) {
        log(.notice, message, metadata: metadata)
    }

    func warning(_ message: String, metadata: LogMetadata = [:]) {
        log(.warning, message, metadata: metadata)
    }

    func error(_ message: String, metadata: LogMetadata = [:]) {
        log(.error, message, metadata: metadata)
    }

    func critical(_ message: String, metadata: LogMetadata = [:]) {
        log(.critical, message, metadata: metadata)
    }
}

public struct NoopLogger: AppLogger {
    public init() {}

    public func log(_ level: LogLevel, _ message: String, metadata: LogMetadata) {}
}
