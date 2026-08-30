import SwiftUI

struct LaunchView: View {
    let isRestoring: Bool

    init(isRestoring: Bool = false) {
        self.isRestoring = isRestoring
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.indigo.opacity(0.95), Color.purple.opacity(0.85)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 20) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 58, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .accessibilityHidden(true)

                VStack(spacing: 6) {
                    Text("EhViewer")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.white)
                    Text(isRestoring ? "正在准备你的资料库…" : "正在启动…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.82))
                }

                if isRestoring {
                    ProgressView()
                        .tint(.white)
                        .padding(.top, 8)
                }
            }
            .multilineTextAlignment(.center)
            .padding(32)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isRestoring ? "EhViewer 正在恢复登录状态" : "EhViewer 正在启动")
    }
}
