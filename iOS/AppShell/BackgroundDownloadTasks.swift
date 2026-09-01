@preconcurrency import BackgroundTasks
import DownloadCore
import UIKit

enum BackgroundDownloadTasks {
    static let processingIdentifier = "org.ehviewer.ios.download.processing"
    static let localTagIdentifier = "org.ehviewer.ios.local-tags.processing"

    @MainActor
    private static var isRegistered = false

    @MainActor
    static func register(coordinator: DownloadCoordinator, localTags: LocalGalleryTagService) {
        guard !isRegistered else { return }
        let downloadsRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: processingIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                let succeeded = await coordinator.performBackgroundMaintenance()
                processingTask.setTaskCompleted(success: succeeded)
            }
            processingTask.expirationHandler = {
                work.cancel()
                Task { await coordinator.suspendScheduling() }
            }
        }
        let tagsRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: localTagIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task {
                let succeeded = await localTags.performBackgroundMaintenance()
                processingTask.setTaskCompleted(success: succeeded)
            }
            processingTask.expirationHandler = {
                work.cancel()
                Task { await localTags.pause() }
            }
        }
        isRegistered = downloadsRegistered && tagsRegistered
    }

    nonisolated static func schedule() {
        Task { @MainActor in
            let request = BGProcessingTaskRequest(identifier: processingIdentifier)
            request.requiresNetworkConnectivity = true
            request.requiresExternalPower = false
            request.earliestBeginDate = Date(timeIntervalSinceNow: 15)
            try? BGTaskScheduler.shared.submit(request)
        }
    }

    nonisolated static func scheduleLocalTags() {
        Task { @MainActor in
            let request = BGProcessingTaskRequest(identifier: localTagIdentifier)
            request.requiresNetworkConnectivity = true
            request.requiresExternalPower = false
            request.earliestBeginDate = Date(timeIntervalSinceNow: 15)
            try? BGTaskScheduler.shared.submit(request)
        }
    }
}

final class AppLifecycleDelegate: NSObject, UIApplicationDelegate {
    func application(
        _: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        let box = BackgroundCompletionBox(completionHandler)
        BackgroundDownloadSessionBridge.registerCompletionHandler(for: identifier) {
            box.call()
        }
    }
}

private final class BackgroundCompletionBox: @unchecked Sendable {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    func call() { handler() }
}
