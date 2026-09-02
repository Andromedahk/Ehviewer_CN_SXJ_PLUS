import Domain
import EHNetworking
import SwiftUI
import WebKit

public struct WebSignInView: View {
    private let login: WebLoginCoordinator
    private let preferredSite: GallerySite
    private let onCompletion: @MainActor (AuthenticationSnapshot) -> Void

    @State private var errorMessage: String?

    public init(
        login: WebLoginCoordinator,
        preferredSite: GallerySite = .exHentai,
        onCompletion: @escaping @MainActor (AuthenticationSnapshot) -> Void = { _ in }
    ) {
        self.login = login
        self.preferredSite = preferredSite
        self.onCompletion = onCompletion
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            LoginWebView(
                login: login,
                preferredSite: preferredSite,
                onCompletion: onCompletion,
                onError: { errorMessage = $0 }
            )
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.red, in: RoundedRectangle(cornerRadius: 8))
                    .padding()
            }
        }
        .navigationTitle("网页登录")
    }
}

#if os(iOS)
private struct LoginWebView: UIViewRepresentable {
    let login: WebLoginCoordinator
    let preferredSite: GallerySite
    let onCompletion: @MainActor (AuthenticationSnapshot) -> Void
    let onError: @MainActor (String) -> Void

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator(
            login: login,
            preferredSite: preferredSite,
            onCompletion: onCompletion,
            onError: onError
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
#elseif os(macOS)
private struct LoginWebView: NSViewRepresentable {
    let login: WebLoginCoordinator
    let preferredSite: GallerySite
    let onCompletion: @MainActor (AuthenticationSnapshot) -> Void
    let onError: @MainActor (String) -> Void

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator(
            login: login,
            preferredSite: preferredSite,
            onCompletion: onCompletion,
            onError: onError
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        makeWebView(coordinator: context.coordinator)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}
#endif

@MainActor
private func makeWebView(coordinator: NavigationCoordinator) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .default()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = coordinator
    Task { @MainActor in
        let evaluatedUserAgent = try? await webView.evaluateJavaScript("navigator.userAgent")
        await coordinator.prepareAndLoad(
            webView,
            userAgent: evaluatedUserAgent as? String
        )
    }
    return webView
}

enum LoginNavigationPolicy {
    private static let cloudflareChallengeHosts: Set<String> = [
        "challenges.cloudflare.com"
    ]
    private static let allowedBlankDocuments: Set<String> = [
        "about:blank",
        "about:srcdoc"
    ]

    static func allows(_ url: URL?, isMainFrame: Bool) -> Bool {
        guard let url else { return false }
        let absoluteString = url.absoluteString.lowercased()
        if allowedBlankDocuments.contains(absoluteString) {
            return !isMainFrame
        }
        guard url.scheme?.caseInsensitiveCompare("https") == .orderedSame,
              let host = url.host?.lowercased() else {
            return false
        }
        return EHIdentityCookie.domains.contains(host)
            || cloudflareChallengeHosts.contains(host)
    }
}

@MainActor
private final class NavigationCoordinator: NSObject, WKNavigationDelegate {
    private let login: WebLoginCoordinator
    private let preferredSite: GallerySite
    private let onCompletion: @MainActor (AuthenticationSnapshot) -> Void
    private let onError: @MainActor (String) -> Void
    private var isCompleting = false

    init(
        login: WebLoginCoordinator,
        preferredSite: GallerySite,
        onCompletion: @escaping @MainActor (AuthenticationSnapshot) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        self.login = login
        self.preferredSite = preferredSite
        self.onCompletion = onCompletion
        self.onError = onError
    }

    func prepareAndLoad(_ webView: WKWebView, userAgent: String?) async {
        await login.prepareForLogin(userAgent: userAgent)
        webView.load(URLRequest(url: login.signInURL))
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        return LoginNavigationPolicy.allows(
            navigationAction.request.url,
            isMainFrame: isMainFrame
        ) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard !isCompleting else { return }
        isCompleting = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { isCompleting = false }
            do {
                if let snapshot = try await login.completeIfAuthenticated(
                    preferredSite: preferredSite
                ) {
                    onCompletion(snapshot)
                }
            } catch {
                onError("网页登录验证失败，请重试。")
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation?,
        withError error: Error
    ) {
        onError("登录页面加载失败，请检查网络。")
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: Error
    ) {
        onError("登录页面加载失败，请检查网络。")
    }
}
