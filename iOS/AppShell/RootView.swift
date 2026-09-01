import Domain
import Features
import Foundation
import SwiftUI
import UIKit

struct RootView: View {
    let container: AppContainer

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var launchCoordinator: LaunchCoordinator
    @StateObject private var themeStore: ThemeStore
    @StateObject private var appSettings: AppSettingsStore
    @StateObject private var privacyGuard: PrivacyGuardModel
    @State private var authentication = AuthenticationSnapshot(state: .restoring)
    @State private var signInPath = NavigationPath()
    @State private var selectedItem: MainNavigationItem? = .home
    @State private var pendingExternalRoute: ExternalEntryRoute?
    @State private var isGuestMode = false
    @State private var isSigningOut = false
    @State private var showingAnalyticsConsent = false

    init(container: AppContainer) {
        self.container = container
        _launchCoordinator = StateObject(wrappedValue: LaunchCoordinator())
        _themeStore = StateObject(wrappedValue: ThemeStore(settings: container.settings))
        let appSettings = AppSettingsStore(settings: container.settings)
        _appSettings = StateObject(wrappedValue: appSettings)
        _privacyGuard = StateObject(
            wrappedValue: PrivacyGuardModel(
                settings: appSettings,
                authenticator: container.biometricAuthenticator
            )
        )
    }

    var body: some View {
        Group {
            switch launchCoordinator.phase {
            case .splash:
                LaunchView()
            case .restoring:
                LaunchView(isRestoring: true)
            case .ready:
                if privacyGuard.isLocked {
                    AppLockView(guardModel: privacyGuard)
                } else if authentication.isSignedIn || isGuestMode {
                    mainContent
                } else {
                    signInContent
                }
            }
        }
        .ehViewerTheme(themeStore.selection)
        .environment(\.locale, appSettings.locale)
        .onOpenURL { url in
            pendingExternalRoute = DeepLinkRouter.route(for: url)
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            guard let url = activity.webpageURL else { return }
            pendingExternalRoute = DeepLinkRouter.route(for: url)
        }
        .onChange(of: scenePhase) { _, phase in
            privacyGuard.scenePhaseDidChange(phase)
        }
        .onChange(of: privacyGuard.isLocked) { _, isLocked in
            if !isLocked && appSettings.analyticsConsent == .undecided {
                showingAnalyticsConsent = true
            }
        }
        .onChange(of: appSettings.privacyAppLockEnabled) { _, _ in
            privacyGuard.syncSettings()
        }
        .onChange(of: appSettings.privacyHideAppSwitcherPreview) { _, _ in
            privacyGuard.syncSettings()
        }
        .onChange(of: appSettings.privacyScreenCaptureProtection) { _, _ in
            privacyGuard.syncSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            privacyGuard.screenCaptureDidChange(isCaptured: UIScreen.main.isCaptured)
        }
        .overlay {
            if privacyGuard.isShieldVisible && !privacyGuard.isLocked {
                PrivacyShieldView()
            }
        }
        .sheet(isPresented: $showingAnalyticsConsent) {
            AnalyticsConsentView(settings: appSettings, isFirstRun: true)
        }
        .task {
            await themeStore.restore()
            await appSettings.restore()
            await container.diagnostics.setSaveParseErrorBodies(
                appSettings.diagnosticsSaveParseErrorResponses
            )
            await privacyGuard.restore()
            privacyGuard.screenCaptureDidChange(isCaptured: UIScreen.main.isCaptured)
            _ = await container.applyNetworkSettings(from: appSettings)
            await container.applyFeatureSettings(from: appSettings)
            await container.storageMigration.restoreAfterLaunch()
            await container.nasIntegrity.restoreAfterLaunch()
            await container.lanMigration.restoreAfterLaunch()
            let restoredAuthentication = await launchCoordinator.start {
                await container.restoreAuthentication()
            }
            if let restoredAuthentication {
                authentication = restoredAuthentication
            }
            if !privacyGuard.isLocked && appSettings.analyticsConsent == .undecided {
                showingAnalyticsConsent = true
            }
        }
    }

    private var signInContent: some View {
        let retry: (() -> Void)? = authentication.state == .needsValidation
            ? { retryAuthentication() }
            : nil
        return RootSignInView(
            container: container,
            authenticationState: authentication.state,
            path: $signInPath,
            onGuestMode: { enterGuestMode() },
            onRetryValidation: retry,
            onCompletion: { snapshot in finishSignIn(snapshot) }
        )
    }

    private var mainContent: some View {
        MainNavigationView(
            selection: $selectedItem,
            authentication: authentication,
            isGuestMode: isGuestMode,
            galleryRepository: container.galleryLists,
            galleryDetailRepository: container.galleryDetails,
            galleryServerRepository: container.galleryServer,
            libraryRepository: container.dataStore,
            downloadRepository: container.dataStore,
            downloadController: container.downloads,
            downloadMaintenance: container.downloads,
            localTagRepository: container.dataStore,
            localTagMaintenance: container.localTags,
            remoteFileDownloader: container.remoteFiles,
            readerPipeline: container.reader,
            localGalleryLibrary: container.localGalleries,
            settings: container.settings,
            searchRepository: container.dataStore,
            themeStore: themeStore,
            appSettings: appSettings,
            smbStorage: container.storage.smb,
            storageMigration: container.storageMigration,
            nasIntegrity: container.nasIntegrity,
            nasDeletionQueue: container.nasDeletionQueue,
            galleryArchive: container.galleryArchive,
            lanMigration: container.lanMigration,
            authenticator: container.biometricAuthenticator,
            networking: container.networking,
            diagnostics: container.diagnostics,
            cacheMaintenance: container.cacheMaintenance,
            appInfo: container.appInfo,
            versionChecker: container.versionChecker,
            pendingExternalRoute: $pendingExternalRoute,
            onSignOut: signOut,
            onRequestSignIn: showSignIn,
            onOpenClipboard: {
                pendingExternalRoute = DeepLinkRouter.routeFromClipboard()
            }
        )
        .overlay {
            if isSigningOut {
                ProgressView("正在退出登录…")
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func finishSignIn(_ snapshot: AuthenticationSnapshot) {
        authentication = snapshot
        isGuestMode = false
        signInPath = NavigationPath()
        selectedItem = .home
    }

    private func enterGuestMode() {
        isGuestMode = true
        signInPath = NavigationPath()
        selectedItem = .home
    }

    private func showSignIn() {
        isGuestMode = false
        signInPath = NavigationPath()
    }

    private func retryAuthentication() {
        authentication = AuthenticationSnapshot(state: .restoring)
        Task { @MainActor in
            authentication = await container.restoreAuthentication()
        }
    }

    private func signOut() {
        guard !isSigningOut else { return }
        isSigningOut = true
        Task { @MainActor in
            defer { isSigningOut = false }
            do {
                try await container.webLogin.signOut()
                authentication = AuthenticationSnapshot(state: .signedOut)
                isGuestMode = false
                selectedItem = .home
            } catch {
                authentication = await container.authentication.snapshot()
            }
        }
    }
}

private struct RootSignInView: View {
    let container: AppContainer
    let authenticationState: AuthenticationState
    @Binding var path: NavigationPath
    let onGuestMode: () -> Void
    let onRetryValidation: (() -> Void)?
    let onCompletion: @MainActor (AuthenticationSnapshot) -> Void

    var body: some View {
        NavigationStack(path: $path) {
            SignInView(
                authenticationState: authenticationState,
                onGuestMode: onGuestMode,
                onRetryValidation: onRetryValidation
            )
            .navigationDestination(for: SignInRoute.self) { route in
                destination(for: route)
            }
        }
    }

    @ViewBuilder
    private func destination(for route: SignInRoute) -> some View {
        switch route {
        case .web:
            WebSignInView(login: container.webLogin, onCompletion: onCompletion)
        case .cookie:
            CookieSignInView(
                authentication: container.authentication,
                webLogin: container.webLogin,
                onCompletion: onCompletion
            )
        }
    }
}
