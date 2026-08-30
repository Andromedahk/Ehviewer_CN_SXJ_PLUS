import Combine
import Domain
import Foundation

/// The small state machine that owns the cold-start handoff.
///
/// Keeping the launch transition in one object prevents a SwiftUI view refresh from creating a
/// second restoration task or stacking another copy of the main route. The coordinator is
/// deliberately main-actor isolated because its state is rendered directly by the app root.
@MainActor
final class LaunchCoordinator: ObservableObject {
    enum Phase: Equatable {
        case splash
        case restoring
        case ready
    }

    @Published private(set) var phase: Phase = .splash
    private var hasStarted = false

    func start(
        restoreAuthentication: @escaping @MainActor () async -> AuthenticationSnapshot
    ) async -> AuthenticationSnapshot? {
        guard !hasStarted else { return nil }
        hasStarted = true
        phase = .restoring

        // Keep the branded splash visible long enough to avoid a one-frame flash on fast restores.
        async let snapshot = restoreAuthentication()
        try? await Task.sleep(nanoseconds: 250_000_000)
        let authentication = await snapshot
        phase = .ready
        return authentication
    }

    #if DEBUG
    func resetForPreview() {
        hasStarted = false
        phase = .splash
    }
    #endif
}
