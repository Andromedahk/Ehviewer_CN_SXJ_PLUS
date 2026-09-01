import Combine
import Domain
import SwiftUI

/// The appearance choices exposed by the Android app, with `automatic` as the iOS default.
public enum AppTheme: String, CaseIterable, Codable, Hashable, Sendable {
    case automatic
    case light
    case dark
    case black

    public var title: String {
        switch self {
        case .automatic: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        case .black: "纯黑"
        }
    }

    public var localizationKey: AppLocalizationKey {
        switch self {
        case .automatic: .themeSystem
        case .light: .themeLight
        case .dark: .themeDark
        case .black: .themeBlack
        }
    }

    public func localizedTitle(locale: Locale = .current) -> String {
        AppLocalization.string(localizationKey, locale: locale)
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .automatic: nil
        case .light: .light
        case .dark, .black: .dark
        }
    }

    public var usesPureBlackBackground: Bool {
        self == .black
    }
}

/// A single owner for the app-wide appearance preference.
@MainActor
public final class ThemeStore: ObservableObject {
    public static let settingsKey = "appearance.theme"

    @Published public private(set) var selection: AppTheme
    private let settings: any SettingsStore

    public init(
        settings: any SettingsStore,
        initialSelection: AppTheme = .automatic
    ) {
        self.settings = settings
        selection = initialSelection
    }

    public func restore() async {
        let rawValue = await settings.string(
            forKey: Self.settingsKey,
            defaultValue: AppTheme.automatic.rawValue
        )
        guard let rawValue, let storedTheme = AppTheme(rawValue: rawValue) else { return }
        selection = storedTheme
    }

    public func setSelection(_ theme: AppTheme) {
        guard selection != theme else { return }
        selection = theme
        let settings = self.settings
        Task {
            await settings.set(theme.rawValue, forKey: Self.settingsKey)
        }
    }
}

private struct EhViewerThemeKey: EnvironmentKey {
    static let defaultValue = AppTheme.automatic
}

public extension EnvironmentValues {
    var ehViewerTheme: AppTheme {
        get { self[EhViewerThemeKey.self] }
        set { self[EhViewerThemeKey.self] = newValue }
    }
}

public extension View {
    /// Applies the shared appearance policy to a feature subtree.
    func ehViewerTheme(_ theme: AppTheme) -> some View {
        environment(\.ehViewerTheme, theme)
            .preferredColorScheme(theme.colorScheme)
            .tint(theme == .black ? .white : .accentColor)
            .background(theme.usesPureBlackBackground ? Color.black : Color.clear)
    }
}
