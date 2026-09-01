import Domain
import OSLog

struct OSLogLogger: AppLogger {
    private let logger: Logger
    private let diagnosticSink: (any DiagnosticLogSink)?

    init(
        subsystem: String = "org.ehviewer.ios",
        diagnosticSink: (any DiagnosticLogSink)? = nil
    ) {
        logger = Logger(subsystem: subsystem, category: "AppShell")
        self.diagnosticSink = diagnosticSink
    }

    func log(_ level: LogLevel, _ message: String, metadata: LogMetadata) {
        diagnosticSink?.recordLog(DiagnosticLogEntry(
            level: level,
            message: message,
            metadata: metadata
        ))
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
