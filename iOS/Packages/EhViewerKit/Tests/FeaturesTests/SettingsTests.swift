import Domain
import Features
import XCTest

final class SettingsTests: XCTestCase {
    func testLanguageChoicesMatchTheDocumentedElevenOptions() {
        XCTAssertEqual(AppLanguageSetting.allCases.count, 11)
        XCTAssertEqual(AppLanguageSetting.system.title, "跟随系统")
        XCTAssertEqual(AppLanguageSetting.taiwanTraditional.rawValue, "zh-TW")
    }

    @MainActor
    func testRestoreLoadsAppearanceReaderDownloadAndNetworkPreferences() async {
        let backing = SettingsStoreProbe()
        await backing.set("grid", forKey: AppSettingsKey.displayMode)
        await backing.set(false, forKey: AppSettingsKey.showTitles)
        await backing.set(true, forKey: AppSettingsKey.showJapaneseTitles)
        await backing.set("large", forKey: AppSettingsKey.thumbnailSize)
        await backing.set("en", forKey: AppSettingsKey.language)
        await backing.set("landscape", forKey: AppSettingsKey.readerRotation)
        await backing.set("bottomRight", forKey: AppSettingsKey.readerStartPosition)
        await backing.set(true, forKey: AppSettingsKey.readerCustomBrightness)
        await backing.set(0.72, forKey: AppSettingsKey.readerBrightness)
        await backing.set(5, forKey: AppSettingsKey.readerWaitSeconds)
        await backing.set(7, forKey: AppSettingsKey.downloadConcurrency)
        await backing.set("width1600", forKey: AppSettingsKey.downloadImageSize)
        await backing.set("http", forKey: AppSettingsKey.networkProxyMode)
        await backing.set("proxy.example.com", forKey: AppSettingsKey.networkProxyHost)
        await backing.set(3128, forKey: AppSettingsKey.networkProxyPort)
        await backing.set(true, forKey: AppSettingsKey.privacyAppLockEnabled)
        await backing.set(false, forKey: AppSettingsKey.privacyHideAppSwitcherPreview)
        await backing.set(false, forKey: AppSettingsKey.privacyScreenCaptureProtection)
        await backing.set("allowed", forKey: AppSettingsKey.analyticsConsent)
        await backing.set(true, forKey: AppSettingsKey.diagnosticsSaveParseErrorResponses)

        let settings = AppSettingsStore(settings: backing)
        await settings.restore()

        XCTAssertEqual(settings.displayMode, .grid)
        XCTAssertFalse(settings.showTitles)
        XCTAssertTrue(settings.showJapaneseTitles)
        XCTAssertEqual(settings.thumbnailSize, .large)
        XCTAssertEqual(settings.language, .english)
        XCTAssertEqual(settings.readerRotation, .landscape)
        XCTAssertEqual(settings.readerStartPosition, .bottomRight)
        XCTAssertTrue(settings.readerCustomBrightness)
        XCTAssertEqual(settings.readerBrightness, 0.72, accuracy: 0.001)
        XCTAssertTrue(settings.readerConfiguration.usesCustomBrightness)
        XCTAssertEqual(settings.readerConfiguration.startPosition, "bottomRight")
        XCTAssertEqual(settings.readerWaitSeconds, 5)
        XCTAssertEqual(settings.downloadConcurrency, 7)
        XCTAssertEqual(settings.downloadImageSize, .width1600)
        XCTAssertEqual(settings.networkProxyMode, .http)
        XCTAssertEqual(settings.networkProxyHost, "proxy.example.com")
        XCTAssertEqual(settings.networkProxyPort, 3128)
        XCTAssertTrue(settings.privacyAppLockEnabled)
        XCTAssertFalse(settings.privacyHideAppSwitcherPreview)
        XCTAssertFalse(settings.privacyScreenCaptureProtection)
        XCTAssertEqual(settings.analyticsConsent, .allowed)
        XCTAssertTrue(settings.diagnosticsSaveParseErrorResponses)
    }

    @MainActor
    func testNetworkSettingsBuildCoreConfigurationsAndValidateProxy() throws {
        let settings = AppSettingsStore(settings: SettingsStoreProbe())
        settings.setNetworkProxyMode(.socks5)
        settings.setNetworkProxyHost("proxy.example.com")
        settings.setNetworkProxyPort(1080)
        settings.setNetworkCustomHosts("e-hentai.org=1.2.3.4")
        settings.setNetworkUseDoH(true)

        let effective = try settings.makeNetworkConfiguration()
        XCTAssertEqual(effective.request.requestTimeoutSeconds, 30)
        XCTAssertEqual(effective.request.maximumConnectionsPerHost, 6)

        if case let .socks5(endpoint, credentials) = effective.advanced.proxy {
            XCTAssertEqual(endpoint.host, "proxy.example.com")
            XCTAssertEqual(endpoint.port, 1080)
            XCTAssertNil(credentials)
        } else {
            XCTFail("Expected the selected SOCKS5 proxy")
        }
        XCTAssertEqual(effective.advanced.hostResolution.customRules.count, 1)
        XCTAssertNotNil(effective.advanced.hostResolution.dnsOverHTTPS)

        settings.setNetworkProxyPort(0)
        XCTAssertThrowsError(try settings.makeNetworkConfiguration()) { error in
            XCTAssertEqual(
                error as? SettingsValidationError,
                .invalidProxy(.invalidPort)
            )
        }
    }

    @MainActor
    func testPersistNowWritesTheSharedPreferenceSnapshot() async {
        let backing = SettingsStoreProbe()
        let settings = AppSettingsStore(settings: backing)
        settings.setDisplayMode(.grid)
        settings.setShowGalleryPages(false)
        settings.setReaderCustomBrightness(true)
        settings.setReaderBrightness(0.8)
        settings.setDownloadTimeout(.seconds300)
        settings.setLanguage(.japanese)
        settings.setPrivacyAppLockEnabled(true)
        settings.setPrivacyHideAppSwitcherPreview(false)
        settings.setPrivacyScreenCaptureProtection(false)
        settings.setAnalyticsConsent(.denied)
        settings.setDiagnosticsSaveParseErrorResponses(true)

        await settings.persistNow()

        let storedDisplayMode = await backing.string(
            forKey: AppSettingsKey.displayMode,
            defaultValue: nil
        )
        let storedShowGalleryPages = await backing.bool(
            forKey: AppSettingsKey.showGalleryPages,
            defaultValue: true
        )
        let storedBrightness = await backing.double(
            forKey: AppSettingsKey.readerBrightness,
            defaultValue: 0
        )
        let storedSaveParseErrors = await backing.bool(
            forKey: AppSettingsKey.diagnosticsSaveParseErrorResponses,
            defaultValue: false
        )
        let storedCustomBrightness = await backing.bool(
            forKey: AppSettingsKey.readerCustomBrightness,
            defaultValue: false
        )
        let storedTimeout = await backing.integer(
            forKey: AppSettingsKey.downloadTimeout,
            defaultValue: 0
        )
        let storedLanguage = await backing.string(
            forKey: AppSettingsKey.language,
            defaultValue: nil
        )
        let storedAppLock = await backing.bool(
            forKey: AppSettingsKey.privacyAppLockEnabled,
            defaultValue: false
        )
        let storedPreviewProtection = await backing.bool(
            forKey: AppSettingsKey.privacyHideAppSwitcherPreview,
            defaultValue: true
        )
        let storedScreenCaptureProtection = await backing.bool(
            forKey: AppSettingsKey.privacyScreenCaptureProtection,
            defaultValue: true
        )
        let storedAnalyticsConsent = await backing.string(
            forKey: AppSettingsKey.analyticsConsent,
            defaultValue: nil
        )

        XCTAssertEqual(storedDisplayMode, "grid")
        XCTAssertFalse(storedShowGalleryPages)
        XCTAssertTrue(storedCustomBrightness)
        XCTAssertEqual(storedBrightness, 0.8, accuracy: 0.001)
        XCTAssertTrue(storedSaveParseErrors)
        XCTAssertEqual(storedTimeout, 300)
        XCTAssertEqual(storedLanguage, "ja")
        XCTAssertTrue(storedAppLock)
        XCTAssertFalse(storedPreviewProtection)
        XCTAssertFalse(storedScreenCaptureProtection)
        XCTAssertEqual(storedAnalyticsConsent, "denied")
    }

    @MainActor
    func testPrivacyGuardLocksOnBackgroundAndUnlocksWithBiometrics() async {
        let settings = AppSettingsStore(settings: SettingsStoreProbe())
        settings.setPrivacyAppLockEnabled(true)
        settings.setPrivacyHideAppSwitcherPreview(true)
        let authenticator = BiometricProbe(type: .faceID, result: true)
        let guardModel = PrivacyGuardModel(
            settings: settings,
            authenticator: authenticator
        )

        await guardModel.restore()

        XCTAssertTrue(guardModel.isLocked)
        XCTAssertEqual(guardModel.biometryType, .faceID)
        let firstUnlock = await guardModel.unlock()
        XCTAssertTrue(firstUnlock)
        XCTAssertFalse(guardModel.isLocked)

        guardModel.scenePhaseDidChange(.inactive)
        XCTAssertTrue(guardModel.isLocked)
        XCTAssertTrue(guardModel.isShieldVisible)

        let secondUnlock = await guardModel.unlock()
        XCTAssertTrue(secondUnlock)
        guardModel.scenePhaseDidChange(.active)
        guardModel.screenCaptureDidChange(isCaptured: true)
        XCTAssertTrue(guardModel.isShieldVisible)
        guardModel.screenCaptureDidChange(isCaptured: false)
        XCTAssertFalse(guardModel.isShieldVisible)
    }
}

private actor BiometricProbe: BiometricAuthenticating {
    let type: BiometricType
    let result: Bool

    init(type: BiometricType, result: Bool) {
        self.type = type
        self.result = result
    }

    func availableBiometry() async -> BiometricType { type }

    func authenticate(reason _: String) async -> Bool { result }
}

private actor SettingsStoreProbe: SettingsStore {
    private var values: [String: ProbeValue] = [:]

    func bool(forKey key: String, defaultValue: Bool) async -> Bool {
        if case let .bool(value) = values[key] { return value }
        return defaultValue
    }

    func integer(forKey key: String, defaultValue: Int) async -> Int {
        if case let .integer(value) = values[key] { return value }
        return defaultValue
    }

    func double(forKey key: String, defaultValue: Double) async -> Double {
        if case let .double(value) = values[key] { return value }
        return defaultValue
    }

    func string(forKey key: String, defaultValue: String?) async -> String? {
        if case let .string(value) = values[key] { return value }
        return defaultValue
    }

    func set(_ value: Bool, forKey key: String) async {
        values[key] = .bool(value)
    }

    func set(_ value: Int, forKey key: String) async {
        values[key] = .integer(value)
    }

    func set(_ value: Double, forKey key: String) async {
        values[key] = .double(value)
    }

    func set(_ value: String?, forKey key: String) async {
        if let value {
            values[key] = .string(value)
        } else {
            values.removeValue(forKey: key)
        }
    }

    func removeValue(forKey key: String) async {
        values.removeValue(forKey: key)
    }

    func containsValue(forKey key: String) async -> Bool {
        values[key] != nil
    }
}

private enum ProbeValue: Sendable {
    case bool(Bool)
    case integer(Int)
    case double(Double)
    case string(String)
}
