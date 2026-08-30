import Domain
import Foundation

public enum NetworkErrorMapper {
    public static func map(_ error: any Error) -> AppError {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            return .cancelled
        }

        guard let code = urlErrorCode(from: error) else {
            return .network(.badResponse)
        }

        return switch code {
        case .cancelled:
            .cancelled
        case .notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed:
            .network(.offline)
        case .timedOut:
            .network(.timeout)
        case .networkConnectionLost:
            .network(.connectionLost)
        default:
            .network(.badResponse)
        }
    }

    public static func map(statusCode: Int) -> AppError {
        return switch statusCode {
        case 401, 403:
            .network(.unauthorized)
        case 408:
            .network(.timeout)
        case 429:
            .network(.rateLimited)
        case 509:
            .quotaExceeded
        default:
            .network(.badResponse)
        }
    }

    static func isRetryable(_ error: any Error) -> Bool {
        guard let code = urlErrorCode(from: error) else {
            return false
        }
        return switch code {
        case .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .networkConnectionLost,
             .notConnectedToInternet,
             .internationalRoamingOff,
             .dataNotAllowed,
             .resourceUnavailable,
             .cannotLoadFromNetwork:
            true
        default:
            false
        }
    }

    static func isRetryable(statusCode: Int) -> Bool {
        statusCode == 408
            || statusCode == 429
            || ((500...599).contains(statusCode) && statusCode != 509)
    }

    private static func urlErrorCode(from error: any Error) -> URLError.Code? {
        if let urlError = error as? URLError {
            return urlError.code
        }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return nil
        }
        return URLError.Code(rawValue: nsError.code)
    }
}
