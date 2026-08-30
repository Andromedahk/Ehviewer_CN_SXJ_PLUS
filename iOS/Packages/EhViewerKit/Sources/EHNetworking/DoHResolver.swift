import Foundation

public enum DoHConfigurationError: Error, Sendable, Equatable {
    case invalidEndpoint
    case invalidTimeout
}

public struct DoHConfiguration: Sendable, Equatable {
    public static let androidEndpoint = "https://77.88.8.1/dns-query"

    public let endpoint: URL
    public let timeoutSeconds: Int

    public init(
        endpointString: String = DoHConfiguration.androidEndpoint,
        timeoutSeconds: Int = 10
    ) throws {
        guard let endpoint = URL(string: endpointString) else {
            throw DoHConfigurationError.invalidEndpoint
        }
        try self.init(endpoint: endpoint, timeoutSeconds: timeoutSeconds)
    }

    public init(endpoint: URL, timeoutSeconds: Int = 10) throws {
        guard endpoint.scheme?.lowercased() == "https",
              endpoint.host != nil else {
            throw DoHConfigurationError.invalidEndpoint
        }
        guard timeoutSeconds > 0 else {
            throw DoHConfigurationError.invalidTimeout
        }
        self.endpoint = endpoint
        self.timeoutSeconds = timeoutSeconds
    }
}

public enum DoHResolutionError: Error, Sendable, Equatable {
    case invalidHost
    case invalidMessage
    case transactionMismatch
    case serverFailure(code: UInt8)
    case httpStatus(Int)
    case badResponse
}

/// RFC 8484 resolver using the same bootstrap endpoint as the Android app.
public actor DoHResolver: DNSOverHTTPSResolving {
    private let configuration: DoHConfiguration
    private let session: URLSession

    public init(
        configuration: DoHConfiguration,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.configuration = configuration
        let foundationConfiguration: URLSessionConfiguration
        if let sessionConfiguration,
           let copiedConfiguration = sessionConfiguration.copy() as? URLSessionConfiguration {
            foundationConfiguration = copiedConfiguration
        } else {
            foundationConfiguration = .ephemeral
        }
        foundationConfiguration.timeoutIntervalForRequest = TimeInterval(
            configuration.timeoutSeconds
        )
        foundationConfiguration.timeoutIntervalForResource = TimeInterval(
            configuration.timeoutSeconds
        )
        foundationConfiguration.httpCookieStorage = nil
        foundationConfiguration.httpShouldSetCookies = false
        foundationConfiguration.urlCache = nil
        foundationConfiguration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: foundationConfiguration)
    }

    public func resolve(host rawHost: String) async throws -> [IPAddress] {
        let host: String
        do {
            host = try NetworkHostValidator.normalizedHost(rawHost)
        } catch {
            throw DoHResolutionError.invalidHost
        }

        let ipv4 = try await query(host: host, type: .a)
        let ipv6 = try await query(host: host, type: .aaaa)
        return Array(Set(ipv4 + ipv6)).sorted { $0.rawValue < $1.rawValue }
    }

    private func query(host: String, type: DNSMessageCodec.QueryType) async throws -> [IPAddress] {
        let transactionID = UInt16.random(in: UInt16.min...UInt16.max)
        let body = try DNSMessageCodec.makeQuery(
            host: host,
            type: type,
            transactionID: transactionID
        )
        var request = URLRequest(url: configuration.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = TimeInterval(configuration.timeoutSeconds)
        request.httpBody = body
        request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        request.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw DoHResolutionError.badResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            throw DoHResolutionError.httpStatus(response.statusCode)
        }
        return try DNSMessageCodec.parseResponse(data, expectedTransactionID: transactionID)
    }
}

enum DNSMessageCodec {
    enum QueryType: UInt16 {
        case a = 1
        case aaaa = 28
    }

    static func makeQuery(
        host: String,
        type: QueryType,
        transactionID: UInt16
    ) throws -> Data {
        let normalizedHost: String
        do {
            normalizedHost = try NetworkHostValidator.normalizedHost(host)
        } catch {
            throw DoHResolutionError.invalidHost
        }

        var message = Data()
        append(transactionID, to: &message)
        append(0x0100, to: &message) // recursion desired
        append(1, to: &message) // one question
        append(0, to: &message)
        append(0, to: &message)
        append(0, to: &message)

        for label in normalizedHost.split(separator: ".") {
            guard !label.isEmpty, label.utf8.count <= 63 else {
                throw DoHResolutionError.invalidHost
            }
            message.append(UInt8(label.utf8.count))
            message.append(contentsOf: label.utf8)
        }
        message.append(0)
        append(type.rawValue, to: &message)
        append(1, to: &message) // IN
        return message
    }

    static func parseResponse(
        _ message: Data,
        expectedTransactionID: UInt16
    ) throws -> [IPAddress] {
        guard message.count >= 12 else {
            throw DoHResolutionError.invalidMessage
        }
        let transactionID = try readUInt16(message, at: 0)
        guard transactionID == expectedTransactionID else {
            throw DoHResolutionError.transactionMismatch
        }
        let flags = try readUInt16(message, at: 2)
        guard flags & 0x8000 != 0 else {
            throw DoHResolutionError.invalidMessage
        }
        let responseCode = UInt8(flags & 0x000f)
        guard responseCode == 0 else {
            throw DoHResolutionError.serverFailure(code: responseCode)
        }
        let questionCount = Int(try readUInt16(message, at: 4))
        let answerCount = Int(try readUInt16(message, at: 6))
        var offset = 12

        for _ in 0..<questionCount {
            offset = try offsetAfterName(message, startingAt: offset)
            guard offset + 4 <= message.count else {
                throw DoHResolutionError.invalidMessage
            }
            offset += 4
        }

        var addresses: [IPAddress] = []
        for _ in 0..<answerCount {
            offset = try offsetAfterName(message, startingAt: offset)
            guard offset + 10 <= message.count else {
                throw DoHResolutionError.invalidMessage
            }
            let type = try readUInt16(message, at: offset)
            let recordClass = try readUInt16(message, at: offset + 2)
            let dataLength = Int(try readUInt16(message, at: offset + 8))
            offset += 10
            guard offset + dataLength <= message.count else {
                throw DoHResolutionError.invalidMessage
            }

            if recordClass == 1, type == QueryType.a.rawValue, dataLength == 4 {
                let value = (0..<4).map { String(message[offset + $0]) }.joined(separator: ".")
                if let address = IPAddress(rawValue: value) {
                    addresses.append(address)
                }
            } else if recordClass == 1,
                      type == QueryType.aaaa.rawValue,
                      dataLength == 16 {
                var groups: [String] = []
                for index in stride(from: 0, to: 16, by: 2) {
                    let high = UInt16(message[offset + index]) << 8
                    let low = UInt16(message[offset + index + 1])
                    groups.append(String(high | low, radix: 16))
                }
                if let address = IPAddress(rawValue: groups.joined(separator: ":")) {
                    addresses.append(address)
                }
            }
            offset += dataLength
        }
        return addresses
    }

    private static func offsetAfterName(_ message: Data, startingAt start: Int) throws -> Int {
        var offset = start
        while true {
            guard offset < message.count else {
                throw DoHResolutionError.invalidMessage
            }
            let length = message[offset]
            if length == 0 {
                return offset + 1
            }
            if length & 0xc0 == 0xc0 {
                guard offset + 1 < message.count else {
                    throw DoHResolutionError.invalidMessage
                }
                return offset + 2
            }
            guard length & 0xc0 == 0 else {
                throw DoHResolutionError.invalidMessage
            }
            offset += 1 + Int(length)
        }
    }

    private static func readUInt16(_ data: Data, at offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 1 < data.count else {
            throw DoHResolutionError.invalidMessage
        }
        return UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
    }

    private static func append(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }
}
