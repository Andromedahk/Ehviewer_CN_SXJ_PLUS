import Domain
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RemoteFileDownloadRequest: Sendable, Equatable {
    public let sourceURL: URL
    public let suggestedFileName: String
    public let headers: [String: String]

    public init(
        sourceURL: URL,
        suggestedFileName: String,
        headers: [String: String] = [:]
    ) {
        self.sourceURL = sourceURL
        self.suggestedFileName = suggestedFileName
        self.headers = headers
    }
}

public struct RemoteFileDownloadResult: Sendable, Equatable {
    public let fileURL: URL
    public let byteCount: Int64

    public init(fileURL: URL, byteCount: Int64) {
        self.fileURL = fileURL
        self.byteCount = byteCount
    }
}

public protocol RemoteFileDownloading: Sendable {
    func download(_ request: RemoteFileDownloadRequest) async throws -> RemoteFileDownloadResult
}

/// Streams server-generated archives and torrent files to a temporary URL before atomically moving
/// them into the app's Files-visible Documents directory. Large archives are never buffered in RAM.
public actor RemoteFileDownloadService: RemoteFileDownloading {
    private let session: URLSession
    private let fileManager: FileManager
    private let destinationDirectory: URL

    public init(
        sessionConfiguration: URLSessionConfiguration? = nil,
        fileManager: FileManager = .default,
        destinationDirectory: URL? = nil
    ) {
        let configuration = sessionConfiguration ?? .default
        configuration.timeoutIntervalForResource = max(
            configuration.timeoutIntervalForResource,
            60 * 60 * 24
        )
        configuration.waitsForConnectivity = true
        session = URLSession(configuration: configuration)
        self.fileManager = fileManager
        self.destinationDirectory = destinationDirectory
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("EhViewer Downloads", isDirectory: true)
    }

    public func download(_ request: RemoteFileDownloadRequest) async throws -> RemoteFileDownloadResult {
        guard request.sourceURL.scheme?.lowercased() == "https"
                || request.sourceURL.scheme?.lowercased() == "http" else {
            throw AppError.remoteProtocolChanged
        }

        var urlRequest = URLRequest(url: request.sourceURL)
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        let temporaryURL: URL
        let response: URLResponse
        do {
            (temporaryURL, response) = try await session.download(for: urlRequest)
        } catch is CancellationError {
            throw AppError.cancelled
        } catch let error as URLError {
            throw Self.map(error)
        } catch {
            throw AppError.network(.badResponse)
        }

        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw AppError.network(.badResponse)
        }

        do {
            try fileManager.createDirectory(
                at: destinationDirectory,
                withIntermediateDirectories: true
            )
            let fileName = Self.sanitizedFileName(
                request.suggestedFileName,
                fallbackExtension: request.sourceURL.pathExtension
            )
            let destination = uniqueDestination(for: fileName)
            try fileManager.moveItem(at: temporaryURL, to: destination)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDestination = destination
            try? mutableDestination.setResourceValues(values)
            let byteCount = (try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?
                .int64Value ?? max(0, response.expectedContentLength)
            return RemoteFileDownloadResult(fileURL: destination, byteCount: byteCount)
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw AppError.storageFull
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {
            throw AppError.permission(.fileAccess)
        } catch {
            throw AppError.file(.notWritable)
        }
    }

    public static func sanitizedFileName(
        _ value: String,
        fallbackExtension: String = ""
    ) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:\0")
            .union(.newlines)
            .union(.controlCharacters)
        let components = value.components(separatedBy: forbidden)
        var result = components.joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix(".") { result.removeFirst() }
        if result.isEmpty { result = "download" }
        if result.count > 180 { result = String(result.prefix(180)) }
        if URL(fileURLWithPath: result).pathExtension.isEmpty, !fallbackExtension.isEmpty {
            result += "." + fallbackExtension
        }
        return result
    }

    private func uniqueDestination(for fileName: String) -> URL {
        let candidate = destinationDirectory.appendingPathComponent(fileName, isDirectory: false)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }

        let base = candidate.deletingPathExtension().lastPathComponent
        let fileExtension = candidate.pathExtension
        var counter = 2
        while true {
            let suffix = fileExtension.isEmpty
                ? "\(base) (\(counter))"
                : "\(base) (\(counter)).\(fileExtension)"
            let value = destinationDirectory.appendingPathComponent(suffix, isDirectory: false)
            if !fileManager.fileExists(atPath: value.path) { return value }
            counter += 1
        }
    }

    private static func map(_ error: URLError) -> AppError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost:
            .network(error.code == .notConnectedToInternet ? .offline : .connectionLost)
        case .timedOut:
            .network(.timeout)
        case .cancelled:
            .cancelled
        case .cannotWriteToFile:
            .file(.notWritable)
        default:
            .network(.badResponse)
        }
    }
}
