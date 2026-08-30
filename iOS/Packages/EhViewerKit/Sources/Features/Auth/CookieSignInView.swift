import Domain
import EHNetworking
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct CookieSignInView: View {
    private let authentication: AuthenticationSession
    private let webLogin: WebLoginCoordinator?
    private let preferredSite: GallerySite
    private let onCompletion: @MainActor (AuthenticationSnapshot) -> Void

    @State private var memberID = ""
    @State private var passHash = ""
    @State private var igneous = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    public init(
        authentication: AuthenticationSession,
        webLogin: WebLoginCoordinator? = nil,
        preferredSite: GallerySite = .exHentai,
        onCompletion: @escaping @MainActor (AuthenticationSnapshot) -> Void = { _ in }
    ) {
        self.authentication = authentication
        self.webLogin = webLogin
        self.preferredSite = preferredSite
        self.onCompletion = onCompletion
    }

    public var body: some View {
        Form {
            Section("身份 Cookie") {
                TextField(EHIdentityCookie.memberID, text: $memberID)
                    .textContentType(.username)
                SecureField(EHIdentityCookie.passHash, text: $passHash)
                    .textContentType(.password)
                SecureField("igneous（EX 可选）", text: $igneous)
            }

            Section {
                Button("从剪贴板粘贴 Cookie") {
                    importClipboard()
                }
                Button {
                    submit()
                } label: {
                    if isSubmitting {
                        ProgressView()
                    } else {
                        Text("验证并登录")
                    }
                }
                .disabled(isSubmitting || memberID.isEmpty || passHash.isEmpty)
            } footer: {
                Text("身份 Cookie 仅保存在系统钥匙串；验证失败不会覆盖当前会话。")
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Cookie 登录")
    }

    private func submit() {
        isSubmitting = true
        errorMessage = nil
        let identity = IdentityCookies(
            memberID: memberID,
            passHash: passHash,
            igneous: igneous
        )
        Task { @MainActor in
            defer { isSubmitting = false }
            do {
                let snapshot = try await authentication.signIn(
                    with: identity,
                    preferredSite: preferredSite
                )
                await webLogin?.synchronizeFromSession()
                onCompletion(snapshot)
            } catch {
                errorMessage = Self.message(for: error)
            }
        }
    }

    private func importClipboard() {
        #if canImport(UIKit)
        let text = UIPasteboard.general.string
        #elseif canImport(AppKit)
        let text = NSPasteboard.general.string(forType: .string)
        #else
        let text: String? = nil
        #endif
        guard let text else {
            errorMessage = "剪贴板中没有文本。"
            return
        }
        do {
            let identity = try IdentityCookieTextParser.parse(text)
            memberID = identity.memberID
            passHash = identity.passHash
            igneous = identity.igneous ?? ""
            errorMessage = nil
        } catch {
            errorMessage = "没有找到完整的身份 Cookie。"
        }
    }

    private static func message(for error: Error) -> String {
        switch error as? AuthenticationSessionError {
        case .invalidMemberID:
            "ipb_member_id 必须为数字。"
        case .invalidPassHash:
            "ipb_pass_hash 必须是 32 位小写字母或数字。"
        case .missingIdentityCookies:
            "缺少登录所需的身份 Cookie。"
        case let .rejectedBySite(site):
            site == .eHentai ? "Cookie 未通过 E-Hentai 验证。" : "ExHentai 当前不可用。"
        case .invalidCookie:
            "Cookie 格式无效。"
        case nil:
            "登录验证暂时失败，请检查网络后重试。"
        }
    }
}
