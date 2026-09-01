public protocol LANMigrationControlling: Sendable {
    func restoreAfterLaunch() async
    func snapshot() async -> LANMigrationSnapshot
    func updates() async -> AsyncStream<LANMigrationSnapshot>
    func discoveredPeers() async -> [LANMigrationPeer]

    func startSending(components: [LANMigrationComponent]) async throws
    func startReceiving(components: [LANMigrationComponent]) async throws
    func connect(to peerID: String) async throws
    func connect(host: String, port: UInt16) async throws
    func pause() async
    func resume() async throws
    func cancel() async
}
