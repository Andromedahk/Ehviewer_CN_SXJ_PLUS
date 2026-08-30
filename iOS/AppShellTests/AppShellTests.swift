import Foundation
import Domain
import XCTest
@testable import EhViewer

@MainActor
final class AppShellTests: XCTestCase {
    func testApplicationShellTargetExists() {
        XCTAssertTrue(String(describing: EhViewerApp.self).contains("EhViewerApp"))
    }

    func testLaunchCoordinatorRestoresOnlyOnce() async {
        let coordinator = LaunchCoordinator()
        var restoreCount = 0

        let first = await coordinator.start {
            restoreCount += 1
            return AuthenticationSnapshot(state: .signedOut)
        }
        let second = await coordinator.start {
            restoreCount += 1
            return AuthenticationSnapshot(state: .signedIn)
        }

        XCTAssertEqual(first?.state, .signedOut)
        XCTAssertNil(second)
        XCTAssertEqual(restoreCount, 1)
        XCTAssertEqual(coordinator.phase, .ready)
    }

    func testDeepLinkRouterForwardsUniversalLinksToTypedRoutes() {
        let route = DeepLinkRouter.route(
            for: URL(string: "https://e-hentai.org/g/7/abcdef1234/")!
        )

        XCTAssertEqual(route, .gallery(gid: 7, token: "abcdef1234", page: nil))
    }
}
