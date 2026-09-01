import Foundation

public enum LANMigrationRole: String, Codable, CaseIterable, Sendable {
    case sender
    case receiver
}

public enum LANMigrationComponent: String, Codable, CaseIterable, Identifiable, Sendable {
    case database
    case settings
    case downloads

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .database: "数据库"
        case .settings: "设置"
        case .downloads: "下载目录"
        }
    }
}

public enum LANMigrationState: String, Codable, Sendable {
    case idle
    case preparing
    case advertising
    case discovering
    case connecting
    case negotiating
    case transferring
    case paused
    case failed
    case completed
    case cancelled
}

public struct LANMigrationPeer: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var endpointDescription: String

    public init(id: String, name: String, endpointDescription: String) {
        self.id = id
        self.name = name
        self.endpointDescription = endpointDescription
    }
}

public struct LANMigrationSnapshot: Codable, Equatable, Sendable {
    public var sessionID: UUID?
    public var role: LANMigrationRole?
    public var state: LANMigrationState
    public var components: [LANMigrationComponent]
    public var peerName: String?
    public var protocolVersion: Int?
    public var totalFiles: Int
    public var completedFiles: Int
    public var totalBytes: Int64
    public var transferredBytes: Int64
    public var currentFile: String?
    public var message: String?
    public var requiresRestart: Bool

    public init(
        sessionID: UUID? = nil,
        role: LANMigrationRole? = nil,
        state: LANMigrationState = .idle,
        components: [LANMigrationComponent] = [],
        peerName: String? = nil,
        protocolVersion: Int? = nil,
        totalFiles: Int = 0,
        completedFiles: Int = 0,
        totalBytes: Int64 = 0,
        transferredBytes: Int64 = 0,
        currentFile: String? = nil,
        message: String? = nil,
        requiresRestart: Bool = false
    ) {
        self.sessionID = sessionID
        self.role = role
        self.state = state
        self.components = components
        self.peerName = peerName
        self.protocolVersion = protocolVersion
        self.totalFiles = max(0, totalFiles)
        self.completedFiles = max(0, completedFiles)
        self.totalBytes = max(0, totalBytes)
        self.transferredBytes = max(0, transferredBytes)
        self.currentFile = currentFile
        self.message = message
        self.requiresRestart = requiresRestart
    }

    public var fractionCompleted: Double {
        if totalBytes > 0 {
            return min(1, max(0, Double(transferredBytes) / Double(totalBytes)))
        }
        guard totalFiles > 0 else { return state == .completed ? 1 : 0 }
        return min(1, max(0, Double(completedFiles) / Double(totalFiles)))
    }
}
