import Domain
import SwiftUI

public enum SignInRoute: Hashable, Sendable {
    case web
    case cookie
}

/// The login landing route. The concrete login screens remain separate destinations so users can
/// cancel or switch methods without rebuilding the root navigation stack.
public struct SignInView: View {
    private let authenticationState: AuthenticationState
    private let onGuestMode: () -> Void
    private let onRetryValidation: (() -> Void)?

    public init(
        authenticationState: AuthenticationState = .signedOut,
        onGuestMode: @escaping () -> Void,
        onRetryValidation: (() -> Void)? = nil
    ) {
        self.authenticationState = authenticationState
        self.onGuestMode = onGuestMode
        self.onRetryValidation = onRetryValidation
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                signInMethods
                guestMode
            }
            .frame(maxWidth: 620)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("登录")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .background(Color.secondary.opacity(0.06))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "person.crop.circle.badge.key.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("登录 E-Hentai")
                .font(.title.bold())
            Text("登录后可以同步收藏、订阅、评论和下载状态。也可以先以游客模式浏览公开内容。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var signInMethods: some View {
        VStack(spacing: 12) {
            NavigationLink(value: SignInRoute.web) {
                SignInMethodRow(
                    title: "网页登录",
                    message: "在受限的 E-Hentai 登录页中完成登录",
                    systemImage: "safari"
                )
            }
            .buttonStyle(.plain)

            NavigationLink(value: SignInRoute.cookie) {
                SignInMethodRow(
                    title: "Cookie 登录",
                    message: "粘贴身份 Cookie，验证通过后保存到钥匙串",
                    systemImage: "key.horizontal"
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var guestMode: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Button("游客模式") {
                onGuestMode()
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("游客模式不会保存登录信息；收藏云端、评分、评论等需要账号的入口会在使用时提示登录。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if authenticationState == .needsValidation, let onRetryValidation {
                Button("重新验证登录状态", action: onRetryValidation)
                    .font(.footnote.weight(.medium))
            }
        }
    }
}

private struct SignInMethodRow: View {
    let title: String
    let message: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .frame(width: 34, height: 34)
                .foregroundStyle(.tint)
                .background(Color.accentColor.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 8)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.secondary.opacity(0.18))
        }
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}
