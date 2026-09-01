import Domain
import SwiftUI

public struct ErrorPresentation: Equatable, Sendable {
    public let title: String
    public let message: String
    public let systemImage: String
    public let actionTitle: String

    public init(
        title: String,
        message: String,
        systemImage: String = "exclamationmark.triangle",
        actionTitle: String = "重试"
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
    }
}

/// Converts stable domain failures into safe, user-facing copy.
public enum ErrorPresenter {
    public static func presentation(for error: AppError) -> ErrorPresentation {
        switch error {
        case .cancelled:
            ErrorPresentation(
                title: "操作已取消",
                message: "这次操作没有产生更改。",
                systemImage: "xmark.circle",
                actionTitle: "重新加载"
            )
        case .authentication(.required):
            ErrorPresentation(
                title: "需要登录",
                message: "登录后才能使用这个功能。",
                systemImage: "person.crop.circle.badge.exclamationmark",
                actionTitle: "去登录"
            )
        case .authentication(.invalidCredentials):
            ErrorPresentation(
                title: "登录信息无效",
                message: "请检查账号信息后再试。",
                systemImage: "person.crop.circle.badge.xmark"
            )
        case .authentication(.expired):
            ErrorPresentation(
                title: "登录已过期",
                message: "请重新登录后继续。",
                systemImage: "person.crop.circle.badge.clock"
            )
        case .authentication(.siteUnavailable):
            ErrorPresentation(
                title: "站点暂时不可用",
                message: "当前站点无法访问，请稍后重试或切换站点。",
                systemImage: "globe.badge.chevron.backward"
            )
        case .permission(.localNetwork):
            ErrorPresentation(
                title: "需要局域网权限",
                message: "请在系统设置中允许 EhViewer 访问局域网。",
                systemImage: "wifi.exclamationmark"
            )
        case .permission(.photoLibrary):
            ErrorPresentation(
                title: "需要照片权限",
                message: "允许访问照片后才能继续这个操作。",
                systemImage: "photo.badge.exclamationmark"
            )
        case .permission(.fileAccess):
            ErrorPresentation(
                title: "文件无法访问",
                message: "请重新选择文件，或检查文件提供方的权限。",
                systemImage: "folder.badge.questionmark"
            )
        case .permission(.keychain):
            ErrorPresentation(
                title: "安全存储不可用",
                message: "系统钥匙串暂时不可用，请稍后重试。",
                systemImage: "lock.trianglebadge.exclamationmark"
            )
        case .network(.offline):
            ErrorPresentation(
                title: "当前处于离线状态",
                message: "连接网络后可以重新加载内容。",
                systemImage: "wifi.slash"
            )
        case .network(.timeout):
            ErrorPresentation(
                title: "请求超时",
                message: "服务器响应时间过长，请稍后再试。",
                systemImage: "clock.badge.exclamationmark"
            )
        case .network(.connectionLost):
            ErrorPresentation(
                title: "连接中断",
                message: "网络连接发生变化，请重新加载。",
                systemImage: "arrow.triangle.2.circlepath"
            )
        case .network(.rateLimited):
            ErrorPresentation(
                title: "请求过于频繁",
                message: "请稍等片刻再继续。",
                systemImage: "hourglass"
            )
        case .network(.unauthorized):
            ErrorPresentation(
                title: "访问未获授权",
                message: "请重新登录或选择可用站点。",
                systemImage: "lock.slash"
            )
        case .network(.badResponse):
            ErrorPresentation(
                title: "服务器返回异常",
                message: "内容暂时无法读取，请稍后重试。",
                systemImage: "server.rack"
            )
        case .quotaExceeded:
            ErrorPresentation(
                title: "图片额度不足",
                message: "当前额度不足以继续加载图片，请稍后再试。",
                systemImage: "gauge.with.dots.needle.67percent"
            )
        case .remoteProtocolChanged:
            ErrorPresentation(
                title: "内容格式发生变化",
                message: "站点返回了无法识别的内容，可以稍后重试。",
                systemImage: "doc.questionmark"
            )
        case .file(.notFound):
            ErrorPresentation(
                title: "找不到文件",
                message: "文件可能已被移动或删除。",
                systemImage: "doc.badge.questionmark"
            )
        case .file(.notReadable):
            ErrorPresentation(
                title: "文件无法读取",
                message: "请检查文件权限，或重新导入一份副本。",
                systemImage: "doc.text.magnifyingglass"
            )
        case .file(.notWritable):
            ErrorPresentation(
                title: "无法写入文件",
                message: "请检查可用空间和目标位置的权限。",
                systemImage: "internaldrive.badge.exclamationmark"
            )
        case .file(.invalidFormat):
            ErrorPresentation(
                title: "不支持的文件格式",
                message: "请选择受支持的图库或归档文件。",
                systemImage: "doc.badge.gearshape"
            )
        case .file(.corrupt):
            ErrorPresentation(
                title: "文件已损坏",
                message: "归档结构或图片数据不完整，请重新获取文件后再试。",
                systemImage: "archivebox.badge.exclamationmark"
            )
        case .file(.emptyArchive):
            ErrorPresentation(
                title: "没有可阅读的图片",
                message: "所选目录或归档中没有受支持的图片文件。",
                systemImage: "photo.stack"
            )
        case .file(.encryptedArchive):
            ErrorPresentation(
                title: "归档已加密",
                message: "当前不能读取需要密码的归档，请先解密后重新导入。",
                systemImage: "archivebox.fill"
            )
        case .file(.conflict):
            ErrorPresentation(
                title: "文件已存在",
                message: "目标位置已有同名文件，请选择其他操作。",
                systemImage: "doc.on.doc"
            )
        case .storageFull:
            ErrorPresentation(
                title: "存储空间不足",
                message: "请释放一些空间后再继续。",
                systemImage: "internaldrive"
            )
        case .database(.migrationFailed), .database(.corrupt):
            ErrorPresentation(
                title: "资料库需要修复",
                message: "原有数据已保留，请导出诊断信息后再继续。",
                systemImage: "externaldrive.badge.exclamationmark"
            )
        case .database(.unavailable), .database(.constraintViolation):
            ErrorPresentation(
                title: "资料库暂时不可用",
                message: "请稍后重试。",
                systemImage: "externaldrive.badge.xmark"
            )
        case .unsupported(.archiveFormat):
            ErrorPresentation(
                title: "暂不支持此归档",
                message: "请导入 ZIP、CBZ 或其他受支持的格式。",
                systemImage: "archivebox"
            )
        case .unsupported(.proxyMode), .unsupported(.remoteStorage):
            ErrorPresentation(
                title: "当前构建不支持此能力",
                message: "请检查应用设置或使用其他存储方式。",
                systemImage: "gearshape.2"
            )
        case .unsupported(.backgroundExecution):
            ErrorPresentation(
                title: "需要回到应用继续",
                message: "系统不会保证此任务在后台持续运行。",
                systemImage: "app.badge"
            )
        case .unsupported(.hentaiAtHomeClient):
            ErrorPresentation(
                title: "尚未分配 H@H 客户端",
                message: "这个分辨率下载需要账户已绑定可用的 Hentai@Home 客户端。",
                systemImage: "server.rack"
            )
        case let .partialFailure(completed, failed):
            ErrorPresentation(
                title: "部分操作未完成",
                message: "已完成 " + String(completed) + " 项，还有 " + String(failed) + " 项需要重试。",
                systemImage: "checkmark.circle.badge.xmark"
            )
        }
    }
}

public struct ErrorPlaceholderView: View {
    private let presentation: ErrorPresentation
    private let retry: (() -> Void)?

    public init(error: AppError, retry: (() -> Void)? = nil) {
        presentation = ErrorPresenter.presentation(for: error)
        self.retry = retry
    }

    public init(presentation: ErrorPresentation, retry: (() -> Void)? = nil) {
        self.presentation = presentation
        self.retry = retry
    }

    public var body: some View {
        ContentUnavailableView {
            Label(presentation.title, systemImage: presentation.systemImage)
        } description: {
            Text(presentation.message)
        } actions: {
            if let retry {
                Button(presentation.actionTitle, action: retry)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
