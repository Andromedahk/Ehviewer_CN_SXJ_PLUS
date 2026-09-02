@preconcurrency import Network
import Domain
import Foundation

public actor LANMigrationCoordinator: LANMigrationControlling {
    private struct LegacyOutgoingGallery: Sendable {
        var manifest: LANLegacyDirectoryManifest
        var sources: [String: URL]
    }

    private struct PersistedState: Codable, Sendable {
        static let currentVersion = 2

        var version = currentVersion
        var snapshot: LANMigrationSnapshot
        var outgoingPackagePath: String?
    }

    private let rootURL: URL
    private let stateURL: URL
    private let packageBuilder: LANMigrationPackageBuilder
    private let inbox: LANMigrationInbox
    private let fileManager: FileManager
    private let logger: any AppLogger
    private let legacyDataImporter: LANLegacyDataImporter?
    private let networkQueue = DispatchQueue(label: "org.ehviewer.ios.lan-migration")

    private var storedSnapshot = LANMigrationSnapshot()
    private var outgoingPackage: LANMigrationPackage?
    private var outgoingPackagePath: String?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var connectionID: UUID?
    private var frameCodec = LANMigrationFrameCodec()
    private var peersByID: [String: NWEndpoint] = [:]
    private var peerModels: [LANMigrationPeer] = []
    private var observers: [UUID: AsyncStream<LANMigrationSnapshot>.Continuation] = [:]
    private var didRestore = false
    private var didSendManifest = false
    private var legacyOutgoing: [LegacyOutgoingGallery] = []
    private var legacyOutgoingIndex = 0
    private var legacyDirectoryNames: [Int64: String] = [:]
    private var legacyExpectedFiles: [Int64: Set<String>] = [:]
    private var legacyCompletedFiles: [Int64: Set<String>] = [:]
    private var legacyExpectedManifestCount = 0

    public init(
        rootURL: URL,
        downloadRoot: URL,
        settingsStore: UserDefaultsSettingsStore,
        databaseExporter: @escaping LANMigrationDatabaseExporter,
        legacyDataImporter: LANLegacyDataImporter? = nil,
        logger: any AppLogger = NoopLogger(),
        fileManager: FileManager = .default
    ) {
        let normalizedRoot = rootURL.standardizedFileURL
        self.rootURL = normalizedRoot
        stateURL = normalizedRoot.appendingPathComponent("coordinator-v2.json")
        packageBuilder = LANMigrationPackageBuilder(
            rootURL: normalizedRoot,
            downloadRoot: downloadRoot,
            settingsStore: settingsStore,
            databaseExporter: databaseExporter,
            fileManager: fileManager
        )
        inbox = LANMigrationInbox(rootURL: normalizedRoot, fileManager: fileManager)
        self.logger = logger
        self.legacyDataImporter = legacyDataImporter
        self.fileManager = fileManager
    }

    public func restoreAfterLaunch() async {
        restoreIfNeeded()
    }

    public func snapshot() async -> LANMigrationSnapshot {
        restoreIfNeeded()
        return storedSnapshot
    }

    public func updates() async -> AsyncStream<LANMigrationSnapshot> {
        restoreIfNeeded()
        let identifier = UUID()
        let (stream, continuation) = AsyncStream<LANMigrationSnapshot>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observers[identifier] = continuation
        continuation.yield(storedSnapshot)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(identifier) }
        }
        return stream
    }

    public func discoveredPeers() async -> [LANMigrationPeer] {
        peerModels
    }

    public func startSending(components: [LANMigrationComponent]) async throws {
        restoreIfNeeded()
        try ensureCanStart()
        stopNetwork()
        discardOutgoingPackage()
        storedSnapshot = LANMigrationSnapshot(
            role: .sender,
            state: .preparing,
            components: normalized(components),
            message: "正在生成一致性快照…"
        )
        publishAndPersist()
        do {
            let package = try await packageBuilder.build(components: storedSnapshot.components)
            outgoingPackage = package
            outgoingPackagePath = package.stateURL.path
            storedSnapshot.sessionID = package.manifest.sessionID
            storedSnapshot.totalFiles = package.manifest.entries.count
            storedSnapshot.totalBytes = package.manifest.totalBytes
            storedSnapshot.state = .advertising
            storedSnapshot.message = "等待接收设备连接"
            publishAndPersist()
            try startListener()
        } catch {
            fail(error)
            throw error
        }
    }

    public func startReceiving(components: [LANMigrationComponent]) async throws {
        restoreIfNeeded()
        try ensureCanStart()
        stopNetwork()
        storedSnapshot = LANMigrationSnapshot(
            role: .receiver,
            state: .discovering,
            components: normalized(components),
            message: "正在发现同一 Wi-Fi 下的设备…"
        )
        publishAndPersist()
        do {
            try startBrowser()
        } catch {
            fail(error)
            throw error
        }
    }

    public func connect(to peerID: String) async throws {
        guard storedSnapshot.role == .receiver,
              let endpoint = peersByID[peerID] else {
            throw AppError.file(.notFound)
        }
        connect(to: endpoint, peerName: peerModels.first(where: { $0.id == peerID })?.name)
    }

    public func connect(host: String, port: UInt16 = 54_321) async throws {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard storedSnapshot.role == .receiver,
              !normalizedHost.isEmpty,
              let networkPort = NWEndpoint.Port(rawValue: port) else {
            throw AppError.network(.badResponse)
        }
        connect(
            to: .hostPort(host: NWEndpoint.Host(normalizedHost), port: networkPort),
            peerName: normalizedHost
        )
    }

    public func pause() async {
        guard [.preparing, .advertising, .discovering, .connecting, .negotiating, .transferring]
            .contains(storedSnapshot.state) else { return }
        stopNetwork()
        storedSnapshot.state = .paused
        storedSnapshot.message = "已暂停；快照和接收断点已保留"
        publishAndPersist()
    }

    public func resume() async throws {
        restoreIfNeeded()
        guard storedSnapshot.state == .paused || storedSnapshot.state == .failed,
              let role = storedSnapshot.role else {
            throw AppError.file(.conflict)
        }
        stopNetwork()
        storedSnapshot.message = nil
        switch role {
        case .sender:
            guard let path = outgoingPackagePath else { throw AppError.file(.notFound) }
            let package = try LANMigrationPackage.load(from: URL(fileURLWithPath: path))
            outgoingPackage = package
            storedSnapshot.state = .advertising
            storedSnapshot.message = "已恢复快照，等待设备重新连接"
            try startListener()
        case .receiver:
            storedSnapshot.state = .discovering
            storedSnapshot.message = "正在重新发现设备；连接后将从断点继续"
            try startBrowser()
        }
        publishAndPersist()
    }

    public func cancel() async {
        stopNetwork()
        if storedSnapshot.role == .receiver {
            try? inbox.discardActiveSession()
            if let sessionID = storedSnapshot.sessionID {
                let sessionRoot = rootURL
                    .appendingPathComponent("Incoming", isDirectory: true)
                    .appendingPathComponent(sessionID.uuidString.lowercased(), isDirectory: true)
                try? fileManager.removeItem(at: sessionRoot)
            }
            try? fileManager.removeItem(at: pendingImportURL)
        }
        discardOutgoingPackage()
        storedSnapshot.state = .cancelled
        storedSnapshot.requiresRestart = false
        storedSnapshot.message = "迁移已取消，未完成的临时数据已清理"
        publishAndPersist()
    }

    private func ensureCanStart() throws {
        guard ![.preparing, .advertising, .discovering, .connecting, .negotiating, .transferring]
            .contains(storedSnapshot.state) else {
            throw AppError.file(.conflict)
        }
        guard !fileManager.fileExists(atPath: pendingImportURL.path) else {
            throw AppError.file(.conflict)
        }
    }

    private var pendingImportURL: URL {
        rootURL.appendingPathComponent("pending-v2.json")
    }

    private func discardOutgoingPackage() {
        if let outgoingPackagePath {
            let packageRoot = URL(fileURLWithPath: outgoingPackagePath).deletingLastPathComponent()
            try? fileManager.removeItem(at: packageRoot)
        }
        outgoingPackage = nil
        outgoingPackagePath = nil
    }

    private func normalized(_ components: [LANMigrationComponent]) -> [LANMigrationComponent] {
        let values = components.isEmpty ? LANMigrationComponent.allCases : components
        return Array(Set(values)).sorted { $0.rawValue < $1.rawValue }
    }

    private func startListener() throws {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        guard let port = NWEndpoint.Port(rawValue: LANMigrationProtocol.legacyPort) else {
            throw AppError.network(.badResponse)
        }
        let listener = try NWListener(using: parameters, on: port)
        let name = Self.serviceName()
        listener.service = NWListener.Service(name: name, type: LANMigrationProtocol.serviceType)
        listener.stateUpdateHandler = { [weak self] state in
            Task { await self?.listenerStateChanged(state) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection) }
        }
        self.listener = listener
        listener.start(queue: networkQueue)
    }

    private func startBrowser() throws {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjour(type: LANMigrationProtocol.serviceType, domain: nil),
            using: parameters
        )
        browser.stateUpdateHandler = { [weak self] state in
            Task { await self?.browserStateChanged(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let values = results.map(\.endpoint)
            Task { await self?.browserResultsChanged(values) }
        }
        self.browser = browser
        browser.start(queue: networkQueue)
    }

    private func connect(to endpoint: NWEndpoint, peerName: String?) {
        browser?.cancel()
        browser = nil
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let connection = NWConnection(to: endpoint, using: parameters)
        install(connection, peerName: peerName)
        storedSnapshot.state = .connecting
        storedSnapshot.peerName = peerName
        storedSnapshot.message = "正在连接…"
        publishAndPersist()
        connection.start(queue: networkQueue)
    }

    private func accept(_ incoming: NWConnection) {
        connection?.cancel()
        install(incoming, peerName: "接收设备")
        storedSnapshot.state = .connecting
        storedSnapshot.peerName = "接收设备"
        storedSnapshot.message = "设备已连接"
        publishAndPersist()
        incoming.start(queue: networkQueue)
    }

    private func install(_ newConnection: NWConnection, peerName: String?) {
        let identifier = UUID()
        connection = newConnection
        connectionID = identifier
        frameCodec = LANMigrationFrameCodec()
        didSendManifest = false
        newConnection.stateUpdateHandler = { [weak self] state in
            Task { await self?.connectionStateChanged(state, id: identifier) }
        }
        receiveNext(on: newConnection, id: identifier)
        if let peerName { storedSnapshot.peerName = peerName }
    }

    private nonisolated func receiveNext(on connection: NWConnection, id: UUID) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) {
            [weak self] data, _, isComplete, error in
            Task {
                await self?.received(data, isComplete: isComplete, error: error, id: id)
            }
        }
    }

    private func received(_ data: Data?, isComplete: Bool, error: NWError?, id: UUID) async {
        guard connectionID == id, let connection else { return }
        do {
            if let data, !data.isEmpty {
                for frame in try frameCodec.append(data) {
                    try await handle(frame)
                }
            }
            if let error { throw error }
            if isComplete {
                connectionLost(message: "连接已关闭；可重新连接继续")
            } else {
                receiveNext(on: connection, id: id)
            }
        } catch {
            fail(error)
            connection.cancel()
        }
    }

    private func handle(_ frame: LANMigrationFrame) async throws {
        switch frame.dataType {
        case LANMigrationProtocol.DataType.hello:
            do {
                let hello = try LANMigrationJSON.decoder.decode(
                    LANProtocolHello.self,
                    from: frame.payload
                )
                try await handleHello(hello)
            } catch where frame.messageType == LANMigrationProtocol.MessageType.received {
                // Android v1 acknowledges unknown DataHand frames. The frame itself is valid; only
                // database/settings and byte-resume extensions are unavailable on that peer. Its
                // original 1005...1007 directory frames are still used for selected downloads.
                try beginLegacyDownloadSend()
            }
        case LANMigrationProtocol.DataType.helloAcknowledgement:
            let acknowledgement = try LANMigrationJSON.decoder.decode(
                LANProtocolHelloAcknowledgement.self,
                from: frame.payload
            )
            try handleHelloAcknowledgement(acknowledgement)
        case LANMigrationProtocol.DataType.migrationManifest:
            let manifest = try LANMigrationJSON.decoder.decode(
                LANMigrationWireManifest.self,
                from: frame.payload
            )
            try handleManifest(manifest)
        case LANMigrationProtocol.DataType.fileRequest:
            let request = try LANMigrationJSON.decoder.decode(
                LANMigrationFileRequest.self,
                from: frame.payload
            )
            try sendRequestedChunk(request)
        case LANMigrationProtocol.DataType.fileChunk:
            let chunk = try LANMigrationWireChunk.decode(payload: frame.payload)
            try handleChunk(chunk)
        case LANMigrationProtocol.DataType.migrationComplete:
            let completion = try LANMigrationJSON.decoder.decode(
                LANMigrationCompletion.self,
                from: frame.payload
            )
            try handleCompletion(completion)
        case LANMigrationProtocol.DataType.directoryManifest:
            try handleLegacyManifest(LANLegacyFrameCodec.decodeManifest(frame))
        case LANMigrationProtocol.DataType.directoryAcknowledgement:
            try handleLegacyAcknowledgement(
                LANLegacyFrameCodec.decodeAcknowledgement(frame)
            )
        case LANMigrationProtocol.DataType.directoryFile:
            try handleLegacyChunk(LANLegacyFrameCodec.decodeFileChunk(frame))
        default:
            // 1001...1004 are valid Android DataHand frames. Keep the connection alive and ACK so
            // an old sender never blocks its queue, even though full logical import uses v2.
            if (1_001...1_004).contains(Int(frame.dataType)) {
                if let legacyDataImporter {
                    try await legacyDataImporter(frame.dataType, frame.payload)
                    storedSnapshot.protocolVersion = 1
                    if frame.pageSize > 0, frame.pageIndex >= frame.pageSize {
                        storedSnapshot.state = .completed
                        storedSnapshot.currentFile = nil
                        storedSnapshot.message = "Android v1 数据已导入"
                    } else {
                        storedSnapshot.state = .transferring
                        storedSnapshot.message = "已导入 Android v1 数据页 \(frame.pageIndex)/\(frame.pageSize)"
                    }
                    publishAndPersist()
                }
                var acknowledgement = frame
                acknowledgement.messageType = LANMigrationProtocol.MessageType.received
                try send(acknowledgement)
            }
        }
    }

    private func handleHello(_ hello: LANProtocolHello) async throws {
        guard hello.supportedVersions.contains(LANMigrationProtocol.currentVersion) else {
            throw LANMigrationProtocolError.unsupportedProtocolVersion
        }
        storedSnapshot.peerName = hello.deviceName
        storedSnapshot.protocolVersion = LANMigrationProtocol.currentVersion
        storedSnapshot.state = .negotiating
        if storedSnapshot.role == .receiver, let sessionID = hello.sessionID {
            storedSnapshot.sessionID = sessionID
        }
        let sessionID: UUID
        if let package = outgoingPackage {
            sessionID = package.manifest.sessionID
        } else if let known = storedSnapshot.sessionID ?? hello.sessionID {
            sessionID = known
        } else {
            sessionID = UUID()
            storedSnapshot.sessionID = sessionID
        }
        let acknowledgement = LANProtocolHelloAcknowledgement(
            deviceName: Self.serviceName(),
            sessionID: sessionID,
            selectedVersion: LANMigrationProtocol.currentVersion,
            capabilities: Self.capabilities
        )
        try send(try LANMigrationJSON.frame(
            acknowledgement,
            messageType: LANMigrationProtocol.MessageType.received,
            dataType: LANMigrationProtocol.DataType.helloAcknowledgement
        ))
        if storedSnapshot.role == .sender { try sendManifestIfNeeded() }
        publishAndPersist()
    }

    private func handleHelloAcknowledgement(
        _ acknowledgement: LANProtocolHelloAcknowledgement
    ) throws {
        guard acknowledgement.selectedVersion == LANMigrationProtocol.currentVersion else {
            throw LANMigrationProtocolError.unsupportedProtocolVersion
        }
        storedSnapshot.peerName = acknowledgement.deviceName
        storedSnapshot.protocolVersion = acknowledgement.selectedVersion
        if storedSnapshot.role == .sender {
            guard acknowledgement.sessionID == outgoingPackage?.manifest.sessionID else {
                throw LANMigrationProtocolError.malformedPayload
            }
            try sendManifestIfNeeded()
        } else {
            storedSnapshot.sessionID = acknowledgement.sessionID
        }
        publishAndPersist()
    }

    private func handleManifest(_ manifest: LANMigrationWireManifest) throws {
        guard storedSnapshot.role == .receiver else { return }
        try LANMigrationManifestValidator.validate(manifest)
        let selected = Set(storedSnapshot.components)
        guard Set(manifest.components).isSubset(of: selected) else {
            throw AppError.file(.conflict)
        }
        let progress = try inbox.accept(manifest)
        storedSnapshot.sessionID = manifest.sessionID
        storedSnapshot.protocolVersion = manifest.protocolVersion
        storedSnapshot.components = manifest.components
        apply(progress)
        storedSnapshot.state = .transferring
        storedSnapshot.message = progress.receivedBytes > 0 ? "已从本地断点继续" : "清单校验完成"
        publishAndPersist()
        try requestNextOrFinish(manifest: manifest)
    }

    private func sendRequestedChunk(_ request: LANMigrationFileRequest) throws {
        guard storedSnapshot.role == .sender,
              let package = outgoingPackage,
              package.manifest.sessionID == request.sessionID,
              let entry = package.manifest.entries.first(where: { $0.path == request.path }),
              request.offset >= 0,
              request.offset <= entry.size else {
            throw LANMigrationProtocolError.malformedPayload
        }
        let source = try package.sourceURL(for: request.path)
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(request.offset))
        let remaining = max(0, entry.size - request.offset)
        let readCount = min(Int64(LANMigrationProtocol.chunkSize), remaining)
        let data = try handle.read(upToCount: Int(readCount)) ?? Data()
        guard Int64(data.count) == readCount else {
            throw LANMigrationProtocolError.truncatedPayload
        }
        let nextOffset = request.offset + Int64(data.count)
        let chunk = LANMigrationWireChunk(
            header: .init(
                sessionID: request.sessionID,
                path: request.path,
                offset: request.offset,
                length: data.count,
                crc32: LANChecksum.crc32(data),
                isLast: nextOffset == entry.size
            ),
            data: data
        )
        try send(LANMigrationFrame(
            messageType: LANMigrationProtocol.MessageType.send,
            dataType: LANMigrationProtocol.DataType.fileChunk,
            flags: nextOffset == entry.size ? LANMigrationProtocol.Flag.lastChunk : 0,
            payload: try chunk.payload()
        ))
        storedSnapshot.state = .transferring
        storedSnapshot.currentFile = request.path
        storedSnapshot.transferredBytes = estimatedProgress(
            manifest: package.manifest,
            path: request.path,
            offset: nextOffset
        )
        storedSnapshot.completedFiles = package.manifest.entries.prefix {
            $0.path != request.path
        }.count + (nextOffset == entry.size ? 1 : 0)
        storedSnapshot.message = "正在发送"
        publishAndPersist()
    }

    private func handleChunk(_ chunk: LANMigrationWireChunk) throws {
        guard storedSnapshot.role == .receiver else { return }
        let progress = try inbox.append(chunk)
        apply(progress)
        storedSnapshot.state = .transferring
        storedSnapshot.message = "已校验并写入分块"
        publishAndPersist()
        guard let sessionID = storedSnapshot.sessionID,
              let manifestSHA = try currentIncomingManifestDigest() else {
            throw LANMigrationProtocolError.malformedPayload
        }
        try requestNextOrFinish(manifest: LANMigrationWireManifest(
            sessionID: sessionID,
            protocolVersion: LANMigrationProtocol.currentVersion,
            components: storedSnapshot.components,
            entries: [],
            manifestSHA256: manifestSHA
        ))
    }

    private func requestNextOrFinish(manifest: LANMigrationWireManifest) throws {
        if let request = try inbox.nextRequest() {
            try send(try LANMigrationJSON.frame(
                request,
                messageType: LANMigrationProtocol.MessageType.received,
                dataType: LANMigrationProtocol.DataType.fileRequest
            ))
            return
        }
        let pending = try inbox.finish()
        let completion = LANMigrationCompletion(
            sessionID: pending.manifest.sessionID,
            manifestSHA256: pending.manifest.manifestSHA256
        )
        try send(try LANMigrationJSON.frame(
            completion,
            messageType: LANMigrationProtocol.MessageType.received,
            dataType: LANMigrationProtocol.DataType.migrationComplete
        ))
        storedSnapshot.state = .completed
        storedSnapshot.completedFiles = storedSnapshot.totalFiles
        storedSnapshot.transferredBytes = storedSnapshot.totalBytes
        storedSnapshot.currentFile = nil
        storedSnapshot.requiresRestart = true
        storedSnapshot.message = "接收与校验完成；重新打开应用后导入"
        publishAndPersist()
    }

    private func handleCompletion(_ completion: LANMigrationCompletion) throws {
        guard storedSnapshot.role == .sender,
              let manifest = outgoingPackage?.manifest,
              completion.sessionID == manifest.sessionID,
              completion.manifestSHA256 == manifest.manifestSHA256 else {
            throw LANMigrationProtocolError.checksumMismatch
        }
        storedSnapshot.state = .completed
        storedSnapshot.completedFiles = storedSnapshot.totalFiles
        storedSnapshot.transferredBytes = storedSnapshot.totalBytes
        storedSnapshot.currentFile = nil
        storedSnapshot.message = "接收端已确认全部校验完成"
        publishAndPersist()
    }

    private func beginLegacyDownloadSend() throws {
        guard storedSnapshot.role == .sender,
              storedSnapshot.components.contains(.downloads),
              let package = outgoingPackage else {
            storedSnapshot.protocolVersion = 1
            storedSnapshot.state = .paused
            storedSnapshot.message = "旧版 Android 仅支持下载目录；数据库和设置需要 v2 对端"
            publishAndPersist()
            return
        }
        if legacyOutgoing.isEmpty {
            legacyOutgoing = try makeLegacyOutgoing(from: package)
            legacyOutgoingIndex = 0
        }
        guard !legacyOutgoing.isEmpty else {
            storedSnapshot.protocolVersion = 1
            storedSnapshot.state = .completed
            storedSnapshot.message = "没有可发送给旧版 Android 的下载目录"
            publishAndPersist()
            return
        }
        storedSnapshot.protocolVersion = 1
        storedSnapshot.state = .transferring
        storedSnapshot.totalFiles = legacyOutgoing.reduce(0) { $0 + $1.manifest.files.count }
        storedSnapshot.completedFiles = 0
        storedSnapshot.totalBytes = legacyOutgoing.flatMap(\.manifest.files)
            .reduce(0) { $0 + max(0, $1.size) }
        storedSnapshot.transferredBytes = 0
        storedSnapshot.message = "已切换到 Android v1 下载目录帧"
        try sendLegacyManifest()
        publishAndPersist()
    }

    private func makeLegacyOutgoing(
        from package: LANMigrationPackage
    ) throws -> [LegacyOutgoingGallery] {
        var grouped: [String: [(String, LANMigrationManifestEntry, URL)]] = [:]
        for entry in package.manifest.entries where entry.component == .downloads {
            let components = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            guard components.count >= 3, components[0] == "downloads" else { continue }
            let directoryName = String(components[1])
            let canonicalRelative = components.dropFirst(2).joined(separator: "/")
            let legacyName: String
            if canonicalRelative.hasPrefix("originals/") {
                legacyName = String(canonicalRelative.dropFirst("originals/".count))
            } else if canonicalRelative.hasPrefix("metadata/") {
                legacyName = String(canonicalRelative.dropFirst("metadata/".count))
            } else {
                legacyName = canonicalRelative
            }
            guard !legacyName.isEmpty else { continue }
            grouped[directoryName, default: []].append((
                legacyName,
                entry,
                try package.sourceURL(for: entry.path)
            ))
        }
        let names = grouped.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        return try names.enumerated().compactMap { offset, directoryName in
            guard let values = grouped[directoryName],
                  let gid = Self.galleryID(from: directoryName) else { return nil }
            var sources: [String: URL] = [:]
            var files: [LANLegacyFileMetadata] = []
            for (name, entry, url) in values.sorted(by: { $0.0 < $1.0 }) {
                guard sources[name] == nil else { continue }
                sources[name] = url
                files.append(LANLegacyFileMetadata(
                    name: name,
                    md5: try LANChecksum.md5(fileAt: url),
                    size: entry.size
                ))
            }
            return LegacyOutgoingGallery(
                manifest: LANLegacyDirectoryManifest(
                    gid: gid,
                    directoryName: directoryName,
                    files: files,
                    pageIndex: Int32(offset + 1),
                    pageSize: Int32(names.count)
                ),
                sources: sources
            )
        }
    }

    private func sendLegacyManifest() throws {
        guard legacyOutgoing.indices.contains(legacyOutgoingIndex) else {
            storedSnapshot.state = .completed
            storedSnapshot.completedFiles = storedSnapshot.totalFiles
            storedSnapshot.transferredBytes = storedSnapshot.totalBytes
            storedSnapshot.currentFile = nil
            storedSnapshot.message = "旧版 Android 下载目录发送完成"
            publishAndPersist()
            return
        }
        let gallery = legacyOutgoing[legacyOutgoingIndex]
        try send(LANLegacyFrameCodec.encodeManifest(gallery.manifest))
        storedSnapshot.currentFile = gallery.manifest.directoryName
        storedSnapshot.message = "等待旧端核对目录清单"
    }

    private func handleLegacyAcknowledgement(
        _ acknowledgement: LANLegacyDirectoryAcknowledgement
    ) throws {
        guard storedSnapshot.role == .sender,
              legacyOutgoing.indices.contains(legacyOutgoingIndex) else { return }
        let gallery = legacyOutgoing[legacyOutgoingIndex]
        guard gallery.manifest.gid == acknowledgement.gid,
              gallery.manifest.directoryName == acknowledgement.directoryName else {
            throw LANMigrationProtocolError.malformedPayload
        }
        let metadata = Dictionary(uniqueKeysWithValues: gallery.manifest.files.map { ($0.name, $0) })
        for name in acknowledgement.filesNeeded {
            guard let source = gallery.sources[name], let file = metadata[name] else { continue }
            try sendLegacyFile(source: source, metadata: file, gid: gallery.manifest.gid)
            storedSnapshot.completedFiles += 1
            storedSnapshot.transferredBytes += max(0, file.size)
            storedSnapshot.currentFile = name
            publishAndPersist()
        }
        let skipped = gallery.manifest.files.count - acknowledgement.filesNeeded.count
        storedSnapshot.completedFiles += max(0, skipped)
        storedSnapshot.transferredBytes += gallery.manifest.files
            .filter { !acknowledgement.filesNeeded.contains($0.name) }
            .reduce(0) { $0 + max(0, $1.size) }
        legacyOutgoingIndex += 1
        try sendLegacyManifest()
        publishAndPersist()
    }

    private func sendLegacyFile(
        source: URL,
        metadata: LANLegacyFileMetadata,
        gid: Int64
    ) throws {
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        let total = max(1, Int((metadata.size + Int64(LANMigrationProtocol.chunkSize) - 1)
            / Int64(LANMigrationProtocol.chunkSize)))
        for index in 0..<total {
            let data = try handle.read(upToCount: LANMigrationProtocol.chunkSize) ?? Data()
            try send(LANLegacyFrameCodec.encodeFileChunk(LANLegacyFileChunk(
                gid: gid,
                name: metadata.name,
                fileMD5: metadata.md5,
                chunkIndex: Int32(index),
                chunkTotal: Int32(total),
                data: data,
                isLast: index == total - 1
            )))
        }
    }

    private func handleLegacyManifest(_ manifest: LANLegacyDirectoryManifest) throws {
        guard storedSnapshot.role == .receiver,
              storedSnapshot.components.contains(.downloads) else {
            throw LANMigrationProtocolError.unsupportedProtocolVersion
        }
        if storedSnapshot.sessionID == nil { storedSnapshot.sessionID = UUID() }
        guard let sessionID = storedSnapshot.sessionID else { return }
        if manifest.pageIndex == 1 {
            legacyDirectoryNames = [:]
            legacyExpectedFiles = [:]
            legacyCompletedFiles = [:]
            storedSnapshot.totalFiles = 0
            storedSnapshot.completedFiles = 0
            storedSnapshot.totalBytes = 0
            storedSnapshot.transferredBytes = 0
        }
        legacyExpectedManifestCount = max(
            legacyExpectedManifestCount,
            Int(manifest.pageSize)
        )
        legacyDirectoryNames[manifest.gid] = manifest.directoryName
        legacyExpectedFiles[manifest.gid] = Set(manifest.files.map(\.name))
        legacyCompletedFiles[manifest.gid, default: []] = []
        var needed: [String] = []
        for file in manifest.files {
            let target = try legacyTargetURL(
                gid: manifest.gid,
                directoryName: manifest.directoryName,
                legacyName: file.name,
                sessionID: sessionID
            )
            if !fileManager.fileExists(atPath: target.path)
                || (try? LANChecksum.md5(fileAt: target).lowercased()) != file.md5.lowercased() {
                needed.append(file.name)
            } else {
                legacyCompletedFiles[manifest.gid, default: []].insert(file.name)
            }
        }
        try send(LANLegacyFrameCodec.encodeAcknowledgement(
            LANLegacyDirectoryAcknowledgement(
                gid: manifest.gid,
                directoryName: manifest.directoryName,
                filesNeeded: needed
            )
        ))
        storedSnapshot.protocolVersion = 1
        storedSnapshot.state = .transferring
        storedSnapshot.totalFiles += manifest.files.count
        storedSnapshot.completedFiles += manifest.files.count - needed.count
        storedSnapshot.totalBytes += manifest.files.reduce(0) { $0 + max(0, $1.size) }
        storedSnapshot.message = "正在接收 Android v1 下载目录；完整文件会按 MD5 复用"
        publishAndPersist()
        try finishLegacyImportIfComplete(expectedManifestCount: Int(manifest.pageSize))
    }

    private func handleLegacyChunk(_ chunk: LANLegacyFileChunk) throws {
        guard storedSnapshot.role == .receiver,
              let sessionID = storedSnapshot.sessionID,
              let directoryName = legacyDirectoryNames[chunk.gid] else { return }
        let target = try legacyTargetURL(
            gid: chunk.gid,
            directoryName: directoryName,
            legacyName: chunk.name,
            sessionID: sessionID
        )
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if chunk.chunkIndex == 0 {
            try? fileManager.removeItem(at: target)
            _ = fileManager.createFile(atPath: target.path, contents: nil)
        }
        guard fileManager.fileExists(atPath: target.path) else {
            throw LANMigrationProtocolError.truncatedPayload
        }
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: chunk.data)
        try handle.synchronize()
        storedSnapshot.currentFile = chunk.name
        storedSnapshot.transferredBytes += Int64(chunk.data.count)
        if chunk.isLast {
            guard try LANChecksum.md5(fileAt: target).lowercased() == chunk.fileMD5.lowercased() else {
                try? fileManager.removeItem(at: target)
                throw LANMigrationProtocolError.checksumMismatch
            }
            legacyCompletedFiles[chunk.gid, default: []].insert(chunk.name)
            storedSnapshot.completedFiles += 1
            try finishLegacyImportIfComplete()
        }
        publishAndPersist()
    }

    private func finishLegacyImportIfComplete(expectedManifestCount: Int? = nil) throws {
        if let expectedManifestCount {
            legacyExpectedManifestCount = max(legacyExpectedManifestCount, expectedManifestCount)
        }
        let knownCount = legacyExpectedFiles.count
        guard legacyExpectedManifestCount > 0,
              knownCount >= legacyExpectedManifestCount else { return }
        guard knownCount > 0,
              legacyExpectedFiles.allSatisfy({ gid, files in
                  files.isSubset(of: legacyCompletedFiles[gid] ?? [])
              }),
              let sessionID = storedSnapshot.sessionID else { return }
        let payloadRoot = rootURL
            .appendingPathComponent("Incoming", isDirectory: true)
            .appendingPathComponent(sessionID.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("Payload", isDirectory: true)
        let downloadRoot = payloadRoot.appendingPathComponent("downloads", isDirectory: true)
        let entries = try migrationEntries(in: downloadRoot, payloadRoot: payloadRoot)
        var manifest = LANMigrationWireManifest(
            sessionID: sessionID,
            protocolVersion: LANMigrationProtocol.currentVersion,
            components: [.downloads],
            entries: entries,
            manifestSHA256: ""
        )
        manifest.manifestSHA256 = try LANMigrationManifestValidator.digest(for: manifest)
        let pending = LANMigrationPendingImport(
            manifest: manifest,
            sessionDirectoryName: sessionID.uuidString.lowercased(),
            installedComponents: [],
            createdAt: Date()
        )
        try LANMigrationJSON.encoder.encode(pending).write(
            to: rootURL.appendingPathComponent("pending-v2.json"),
            options: .atomic
        )
        storedSnapshot.state = .completed
        storedSnapshot.requiresRestart = true
        storedSnapshot.currentFile = nil
        storedSnapshot.message = "Android v1 下载目录已完成 MD5 校验；重启后导入"
    }

    private func legacyTargetURL(
        gid: Int64,
        directoryName: String,
        legacyName: String,
        sessionID: UUID
    ) throws -> URL {
        try LANMigrationManifestValidator.validate(relativePath: directoryName + "/" + legacyName)
        let galleryRoot = rootURL
            .appendingPathComponent("Incoming", isDirectory: true)
            .appendingPathComponent(sessionID.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("Payload/downloads", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
        let extensionName = URL(fileURLWithPath: legacyName).pathExtension.lowercased()
        let imageExtensions = Set(["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif"])
        let isFlatImage = imageExtensions.contains(extensionName) && !legacyName.contains("/")
        let targetRoot = isFlatImage
            ? galleryRoot
            : galleryRoot.appendingPathComponent("metadata", isDirectory: true)
        let target = targetRoot.appendingPathComponent(legacyName, isDirectory: false)
            .standardizedFileURL
        guard target.path.hasPrefix(galleryRoot.path + "/") else {
            throw LANMigrationProtocolError.invalidPath
        }
        return target
    }

    private func migrationEntries(
        in downloadRoot: URL,
        payloadRoot: URL
    ) throws -> [LANMigrationManifestEntry] {
        guard let enumerator = fileManager.enumerator(
            at: downloadRoot,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [] }
        var entries: [LANMigrationManifestEntry] = []
        while let url = enumerator.nextObject() as? URL {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let path = String(url.path.dropFirst(payloadRoot.path.count + 1))
            try LANMigrationManifestValidator.validate(relativePath: path)
            entries.append(LANMigrationManifestEntry(
                path: path,
                component: .downloads,
                size: Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0),
                sha256: try LANChecksum.sha256(fileAt: url)
            ))
        }
        return entries.sorted { $0.path < $1.path }
    }

    private static func galleryID(from directoryName: String) -> Int64? {
        let digits = directoryName.prefix { $0.isNumber }
        return Int64(digits)
    }

    private func sendManifestIfNeeded() throws {
        guard !didSendManifest, let package = outgoingPackage else { return }
        didSendManifest = true
        try send(try LANMigrationJSON.frame(
            package.manifest,
            messageType: LANMigrationProtocol.MessageType.send,
            dataType: LANMigrationProtocol.DataType.migrationManifest
        ))
        storedSnapshot.state = .negotiating
        storedSnapshot.message = "已发送文件清单，等待断点请求"
    }

    private func sendHello() throws {
        let hello = LANProtocolHello(
            deviceName: Self.serviceName(),
            sessionID: outgoingPackage?.manifest.sessionID ?? storedSnapshot.sessionID,
            supportedVersions: [LANMigrationProtocol.currentVersion, LANMigrationProtocol.minimumVersion],
            capabilities: Self.capabilities
        )
        try send(try LANMigrationJSON.frame(
            hello,
            messageType: LANMigrationProtocol.MessageType.send,
            dataType: LANMigrationProtocol.DataType.hello
        ))
    }

    private func send(_ frame: LANMigrationFrame) throws {
        guard let connection else { throw AppError.network(.connectionLost) }
        let data = try LANMigrationFrameCodec.encode(frame)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            Task { await self?.networkSendFailed(error) }
        })
    }

    private func currentIncomingManifestDigest() throws -> String? {
        guard let sessionID = storedSnapshot.sessionID else { return nil }
        let checkpointURL = rootURL
            .appendingPathComponent("Incoming", isDirectory: true)
            .appendingPathComponent(sessionID.uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("checkpoint-v2.json")
        struct DigestEnvelope: Decodable { var manifest: LANMigrationWireManifest }
        return try LANMigrationJSON.decoder.decode(
            DigestEnvelope.self,
            from: Data(contentsOf: checkpointURL)
        ).manifest.manifestSHA256
    }

    private func apply(_ progress: LANMigrationInboxProgress) {
        storedSnapshot.totalFiles = progress.totalFiles
        storedSnapshot.completedFiles = progress.completedFiles
        storedSnapshot.totalBytes = progress.totalBytes
        storedSnapshot.transferredBytes = progress.receivedBytes
        storedSnapshot.currentFile = progress.currentFile
    }

    private func estimatedProgress(
        manifest: LANMigrationWireManifest,
        path: String,
        offset: Int64
    ) -> Int64 {
        var total: Int64 = 0
        for entry in manifest.entries {
            if entry.path == path { return total + min(entry.size, max(0, offset)) }
            total += entry.size
        }
        return total
    }

    private func listenerStateChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            logger.info("LAN migration listener is ready", metadata: [
                "port": String(LANMigrationProtocol.legacyPort)
            ])
        case let .failed(error):
            fail(error)
        case .cancelled:
            break
        default:
            break
        }
    }

    private func browserStateChanged(_ state: NWBrowser.State) {
        if case let .failed(error) = state { fail(error) }
    }

    private func browserResultsChanged(_ results: [NWEndpoint]) {
        var endpoints: [String: NWEndpoint] = [:]
        var models: [LANMigrationPeer] = []
        for endpoint in results {
            let id = String(describing: endpoint)
            endpoints[id] = endpoint
            let name: String
            if case let .service(serviceName, _, _, _) = endpoint {
                name = serviceName
            } else {
                name = id
            }
            models.append(LANMigrationPeer(id: id, name: name, endpointDescription: id))
        }
        peersByID = endpoints
        peerModels = models.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        publish()
    }

    private func connectionStateChanged(_ state: NWConnection.State, id: UUID) async {
        guard connectionID == id else { return }
        switch state {
        case .ready:
            storedSnapshot.state = .negotiating
            storedSnapshot.message = "正在进行版本与能力握手"
            publishAndPersist()
            do { try sendHello() } catch { fail(error) }
        case let .failed(error):
            connectionLost(message: "连接中断：\(error.localizedDescription)")
        case .cancelled:
            break
        default:
            break
        }
    }

    private func networkSendFailed(_ error: NWError) {
        connectionLost(message: "发送中断：\(error.localizedDescription)")
    }

    private func connectionLost(message: String) {
        guard storedSnapshot.state != .completed,
              storedSnapshot.state != .cancelled else { return }
        connection?.cancel()
        connection = nil
        connectionID = nil
        storedSnapshot.state = .paused
        storedSnapshot.message = message
        publishAndPersist()
    }

    private func fail(_ error: Error) {
        storedSnapshot.state = .failed
        storedSnapshot.message = Self.message(for: error)
        publishAndPersist()
        logger.warning("LAN migration failed", metadata: [
            "error": String(describing: error)
        ])
    }

    private func stopNetwork() {
        connection?.cancel()
        listener?.cancel()
        browser?.cancel()
        connection = nil
        connectionID = nil
        listener = nil
        browser = nil
        peersByID = [:]
        peerModels = []
        didSendManifest = false
        legacyOutgoing = []
        legacyOutgoingIndex = 0
        legacyDirectoryNames = [:]
        legacyExpectedFiles = [:]
        legacyCompletedFiles = [:]
        legacyExpectedManifestCount = 0
    }

    private func restoreIfNeeded() {
        guard !didRestore else { return }
        didRestore = true
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? LANMigrationJSON.decoder.decode(PersistedState.self, from: data),
              state.version == PersistedState.currentVersion else { return }
        storedSnapshot = state.snapshot
        outgoingPackagePath = state.outgoingPackagePath
        if [.preparing, .advertising, .discovering, .connecting, .negotiating, .transferring]
            .contains(storedSnapshot.state) {
            storedSnapshot.state = .paused
            storedSnapshot.message = "应用曾在迁移中退出；可从保存的断点继续"
        }
        if let outgoingPackagePath,
           let package = try? LANMigrationPackage.load(
               from: URL(fileURLWithPath: outgoingPackagePath)
           ) {
            outgoingPackage = package
        }
        publishAndPersist()
    }

    private func publishAndPersist() {
        do {
            try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
            let state = PersistedState(
                snapshot: storedSnapshot,
                outgoingPackagePath: outgoingPackagePath
            )
            try LANMigrationJSON.encoder.encode(state).write(to: stateURL, options: .atomic)
        } catch {
            logger.warning("Unable to persist LAN migration checkpoint")
        }
        publish()
    }

    private func publish() {
        for continuation in observers.values { continuation.yield(storedSnapshot) }
    }

    private func removeObserver(_ identifier: UUID) {
        observers.removeValue(forKey: identifier)
    }

    private static let capabilities = [
        "database", "settings", "downloads", "sha256", "crc32", "resume"
    ]

    private static func serviceName() -> String {
        let raw = ProcessInfo.processInfo.hostName
        return String(raw.prefix(48))
    }

    private static func message(for error: Error) -> String {
        switch error {
        case LANMigrationProtocolError.checksumMismatch:
            "校验失败，损坏的分块已丢弃，可重新连接重试"
        case LANMigrationProtocolError.unsupportedProtocolVersion:
            "对方仅支持旧协议，无法迁移数据库和设置"
        case let appError as AppError:
            appError.localizedDescription
        default:
            String(describing: error)
        }
    }
}
