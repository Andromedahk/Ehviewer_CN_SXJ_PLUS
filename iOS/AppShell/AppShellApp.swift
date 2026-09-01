import Database
import Domain
import Features
import SwiftUI

@main
struct EhViewerApp: App {
    @UIApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var lifecycleDelegate
    @Environment(\.scenePhase) private var scenePhase

    private let container: AppContainer?
    private let startupError: AppError?

    init() {
        do {
            let container = try CompositionRoot().makeContainer()
            self.container = container
            startupError = nil
            BackgroundDownloadTasks.register(
                coordinator: container.downloads,
                localTags: container.localTags,
                nasDeletions: container.nasDeletionQueue
            )
            Task { await container.downloads.performBackgroundMaintenance() }
            Task { await container.localTags.prepareIndex() }
            Task { await container.nasDeletionQueue.restoreAfterLaunch() }
            Task { await container.galleryArchive.restoreAfterLaunch() }
            container.logger.info("AppShell started")
        } catch {
            container = nil
            startupError = (error as? DatabaseError)?.appError ?? .database(.unavailable)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                RootView(container: container)
            } else {
                ErrorPlaceholderView(
                    error: startupError ?? .database(.unavailable)
                )
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, let container else { return }
            Task { await container.galleryArchive.pause() }
            Task { await container.lanMigration.pause() }
        }
    }
}
