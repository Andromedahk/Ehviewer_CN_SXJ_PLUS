import Darwin
import Foundation

public enum NetworkAddressValidationError: Error, Sendable, Equatable {
    case invalidHost
    case invalidIPAddress
    case duplicateHost
}

public struct IPAddress: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard Self.isValid(rawValue) else {
            return nil
        }
        self.rawValue = rawValue
    }

    public init(validating value: String) throws {
        guard Self.isValid(value) else {
            throw NetworkAddressValidationError.invalidIPAddress
        }
        rawValue = value
    }

    public var isIPv6: Bool {
        rawValue.contains(":")
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard Self.isValid(value) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected an IPv4 or IPv6 address"
            )
        }
        rawValue = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    private static func isValid(_ value: String) -> Bool {
        var ipv4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            return true
        }
        var ipv6 = in6_addr()
        return value.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1
    }
}

enum NetworkHostValidator {
    static func normalizedHost(_ rawValue: String) throws -> String {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix(".") {
            value.removeLast()
        }
        guard !value.isEmpty, value.utf8.count <= 253 else {
            throw NetworkAddressValidationError.invalidHost
        }
        if IPAddress(rawValue: value) != nil {
            return value
        }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            guard !label.isEmpty,
                  label.utf8.count <= 63,
                  label.first != "-",
                  label.last != "-" else {
                return false
            }
            return label.utf8.allSatisfy {
                ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45
            }
        }) else {
            throw NetworkAddressValidationError.invalidHost
        }
        return value
    }
}
