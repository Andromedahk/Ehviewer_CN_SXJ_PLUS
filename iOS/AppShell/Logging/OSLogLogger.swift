import Domain
import OSLog

struct OSLogLogger: AppLogger {
    private let logger: Logger

    init(subsystem: String = "org.ehviewer.ios") {
        logger = Logger(subsystem: subsystem, category: "AppShell")
    }

    func log(_ level: LogLevel, _ message: String, metadata: LogMetadata) {
        // Metadata is already expected to be redacted by the caller. Keep the
        // initial implementation conservative and avoid serializing it here.
        switch level {
        case .trace, .debug:
            logger.debug("\(message, privacy: .public)")
        case .info:
            logger.info("\(message, privacy: .public)")
        case .notice:
            logger.notice("\(message, privacy: .public)")
        case .warning:
            logger.warning("\(message, privacy: .public)")
        case .error:
            logger.error("\(message, privacy: .public)")
        case .critical:
            logger.critical("\(message, privacy: .public)")
        }
    }
}
