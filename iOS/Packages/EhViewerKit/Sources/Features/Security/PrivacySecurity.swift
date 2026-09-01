import Combine
import Domain
import SwiftUI

public enum AnalyticsConsent: String, CaseIterable, Codable, Equatable, Sendable {
    case undecided
    case allowed
    case denied

    public var title: String {
        switch self {
        case .undecided: "尚未选择"
        case .allowed: "已开启"
        case .denied: "已关闭"
        }
    }
}

/// Coordinates the app-wide privacy gate and the content shield used for inactive scenes.
///
/// This object intentionally knows only about feature settings and the biometric port. UIKit
/// lifecycle notifications stay in the app shell, which keeps this state machine easy to test.
@MainActor
public final class PrivacyGuardModel: ObservableObject {
    @Published public private(set) var isLocked = false
    @Published public private(set) var isShieldVisible = false
    @Published public private(set) var biometryType: BiometricType = .none
    @Published public private(set) var lastAuthenticationFailed = false

    private let settings: AppSettingsStore
    private let authenticator: (any BiometricAuthenticating)?
    private var scenePhase: ScenePhase = .active
    private var isScreenCaptured = false

    public init(
        settings: AppSettingsStore,
        authenticator: (any BiometricAuthenticating)? = nil
    ) {
        self.settings = settings
        self.authenticator = authenticator
    }

    public func restore() async {
        if let authenticator {
            biometryType = await authenticator.availableBiometry()
        }
        isLocked = settings.privacyAppLockEnabled
        recomputeShield()
    }

    public func syncSettings() {
        if !settings.privacyAppLockEnabled {
            isLocked = false
            lastAuthenticationFailed = false
        }
        recomputeShield()
    }

    public func scenePhaseDidChange(_ phase: ScenePhase) {
        scenePhase = phase
        switch phase {
        case .inactive, .background:
            if settings.privacyAppLockEnabled {
                isLocked = true
            }
        case .active:
            break
        @unknown default:
            break
        }
        recomputeShield()
    }

    public func screenCaptureDidChange(isCaptured: Bool) {
        isScreenCaptured = isCaptured
        recomputeShield()
    }

    @discardableResult
    public func unlock() async -> Bool {
        guard settings.privacyAppLockEnabled else {
            isLocked = false
            recomputeShield()
            return true
        }

        guard let authenticator else {
            lastAuthenticationFailed = true
            recomputeShield()
            return false
        }

        lastAuthenticationFailed = false
        let succeeded = await authenticator.authenticate(
            reason: "解锁 EhViewer 以查看隐私内容"
        )
        if succeeded {
            isLocked = false
        } else {
            lastAuthenticationFailed = true
        }
        recomputeShield()
        return succeeded
    }

    private func recomputeShield() {
        let hidesInactiveContent = scenePhase != .active
            && settings.privacyHideAppSwitcherPreview
        let hidesCapturedContent = isScreenCaptured
            && settings.privacyScreenCaptureProtection
        isShieldVisible = isLocked || hidesInactiveContent || hidesCapturedContent
    }
}

public struct PrivacyShieldView: View {
    public init() {}

    public var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(.white)
                Text("内容已隐藏")
                    .font(.headline)
                Text("返回应用后继续使用")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
            }
            .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("隐私保护已启用，内容已隐藏")
    }
}

public struct AppLockView: View {
    @ObservedObject private var guardModel: PrivacyGuardModel
    @State private var isAuthenticating = false

    public init(guardModel: PrivacyGuardModel) {
        _guardModel = ObservedObject(wrappedValue: guardModel)
    }

    public var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "lock.circle.fill")
                    .font(.system(size: 58, weight: .semibold))
                    .foregroundStyle(.tint)

                VStack(spacing: 6) {
                    Text("EhViewer 已锁定")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("验证身份后才能查看内容")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                }

                Button {
                    Task { await authenticate() }
                } label: {
                    Label(buttonTitle, systemImage: buttonSystemImage)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAuthenticating)
                .padding(.top, 6)

                if guardModel.lastAuthenticationFailed {
                    Text("验证未通过，请重试。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(32)
            .frame(maxWidth: 360)
        }
        .task {
            await authenticate()
        }
        .accessibilityElement(children: .contain)
    }

    private var buttonTitle: String {
        guardModel.biometryType == .none
            ? "验证并解锁"
            : "使用 (guardModel.biometryType.title) 解锁"
    }

    private var buttonSystemImage: String {
        switch guardModel.biometryType {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .none: "lock"
        }
    }

    @MainActor
    private func authenticate() async {
        guard !isAuthenticating, guardModel.isLocked else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        _ = await guardModel.unlock()
    }
}

public struct AnalyticsConsentView: View {
    @ObservedObject private var settings: AppSettingsStore
    @Environment(\.dismiss) private var dismiss
    private let isFirstRun: Bool

    public init(settings: AppSettingsStore, isFirstRun: Bool = false) {
        _settings = ObservedObject(wrappedValue: settings)
        self.isFirstRun = isFirstRun
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("只收集匿名的崩溃与性能信息，用于改进 EhViewer。", systemImage: "chart.bar.xaxis")
                    Label("不会上传标题、标签、图片、Cookie、账号或完整本地路径。", systemImage: "hand.raised")
                    Label("你可以随时在设置的隐私页面关闭。", systemImage: "arrow.uturn.backward")
                } header: {
                    Text("统计说明")
                }

                Section {
                    Button {
                        settings.setAnalyticsConsent(.allowed)
                        dismiss()
                    } label: {
                        Label("同意并开启匿名统计", systemImage: "checkmark.circle")
                    }

                    Button {
                        settings.setAnalyticsConsent(.denied)
                        dismiss()
                    } label: {
                        Label("拒绝并关闭统计", systemImage: "xmark.circle")
                    }
                    .foregroundStyle(.primary)
                } footer: {
                    Text("关闭统计不会影响登录、浏览、下载或阅读功能。")
                }
            }
            .navigationTitle("分析统计授权")
        }
        .interactiveDismissDisabled(isFirstRun)
    }
}

public struct PrivacySettingsView: View {
    @ObservedObject private var settings: AppSettingsStore
    private let authenticator: (any BiometricAuthenticating)?
    @State private var showingAnalyticsConsent = false
    @State private var isAuthenticating = false
    @State private var alertMessage: String?

    public init(
        settings: AppSettingsStore,
        authenticator: (any BiometricAuthenticating)? = nil
    ) {
        _settings = ObservedObject(wrappedValue: settings)
        self.authenticator = authenticator
    }

    public var body: some View {
        Form {
            Section("应用锁") {
                Toggle("使用 Face ID/Touch ID 解锁", isOn: appLockBinding)
                    .disabled(isAuthenticating)

                Text("开启后，冷启动和从后台返回时需要通过设备生物识别；系统会在必要时提供设备密码作为备用验证。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("防社死保护") {
                Toggle(
                    "隐藏任务切换器预览",
                    isOn: boolBinding(
                        get: \.privacyHideAppSwitcherPreview,
                        set: settings.setPrivacyHideAppSwitcherPreview
                    )
                )
                Toggle(
                    "录屏和镜像时隐藏内容",
                    isOn: boolBinding(
                        get: \.privacyScreenCaptureProtection,
                        set: settings.setPrivacyScreenCaptureProtection
                    )
                )
                Text("iOS 不允许应用彻底禁止系统截图；开启后会在录屏或屏幕镜像时遮挡内容。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("分析统计") {
                Toggle("允许匿名统计", isOn: analyticsBinding)

                HStack {
                    Label("当前授权", systemImage: "checkmark.shield")
                    Spacer()
                    Text(settings.analyticsConsent.title)
                        .foregroundStyle(.secondary)
                }

                Button("查看统计说明") {
                    showingAnalyticsConsent = true
                }
            }
        }
        .navigationTitle("隐私")
        .sheet(isPresented: $showingAnalyticsConsent) {
            AnalyticsConsentView(settings: settings)
        }
        .alert("无法开启应用锁", isPresented: alertBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "当前设备不支持 Face ID 或 Touch ID。")
        }
    }

    private var appLockBinding: Binding<Bool> {
        Binding(
            get: { settings.privacyAppLockEnabled },
            set: { desiredValue in
                Task { @MainActor in
                    await setAppLock(desiredValue)
                }
            }
        )
    }

    private var analyticsBinding: Binding<Bool> {
        Binding(
            get: { settings.analyticsConsent == .allowed },
            set: { enabled in
                if enabled {
                    showingAnalyticsConsent = true
                } else {
                    settings.setAnalyticsConsent(.denied)
                }
            }
        )
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { alertMessage != nil },
            set: { isPresented in
                if !isPresented { alertMessage = nil }
            }
        )
    }

    private func boolBinding(
        get: KeyPath<AppSettingsStore, Bool>,
        set: @escaping @MainActor (Bool) -> Void
    ) -> Binding<Bool> {
        Binding(
            get: { settings[keyPath: get] },
            set: { value in
                Task { @MainActor in set(value) }
            }
        )
    }

    @MainActor
    private func setAppLock(_ enabled: Bool) async {
        guard !isAuthenticating else { return }
        guard enabled else {
            settings.setPrivacyAppLockEnabled(false)
            return
        }

        guard let authenticator else {
            alertMessage = "当前应用未配置生物识别服务。"
            return
        }

        isAuthenticating = true
        defer { isAuthenticating = false }
        let biometry = await authenticator.availableBiometry()
        guard biometry != .none else {
            alertMessage = "当前设备不支持 Face ID 或 Touch ID，请先在系统设置中启用生物识别。"
            return
        }
        guard await authenticator.authenticate(reason: "验证身份以开启 EhViewer 应用锁") else {
            return
        }
        settings.setPrivacyAppLockEnabled(true)
    }
}
