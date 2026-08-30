import UIKit
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private static let appGroup = "group.org.ehviewer.ios"
    private var hasStarted = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStarted else { return }
        hasStarted = true
        handleInputItems()
    }

    private func handleInputItems() {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let providers = item.attachments,
              !providers.isEmpty else {
            finish()
            return
        }

        if let imageProvider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }) {
            imageProvider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) {
                [weak self] data, _ in
                guard let data else {
                    Task { @MainActor in self?.finish() }
                    return
                }
                Task { @MainActor in self?.openImage(data) }
            }
            return
        }

        let textType = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        })
        let urlType = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        })
        if let provider = textType ?? urlType {
            let typeIdentifier = textType == nil ? UTType.url.identifier : UTType.plainText.identifier
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { [weak self] data, _ in
                guard let data, let text = String(data: data, encoding: .utf8) else {
                    Task { @MainActor in self?.finish() }
                    return
                }
                Task { @MainActor in self?.openText(text) }
            }
            return
        }

        finish()
    }

    private func openText(_ text: String) {
        guard var components = URLComponents(string: "ehviewer://share/text") else {
            finish()
            return
        }
        components.queryItems = [URLQueryItem(name: "text", value: text)]
        guard let url = components.url else {
            finish()
            return
        }
        openHostApp(url)
    }

    private func openImage(_ data: Data) {
        guard let incomingDirectory = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Self.appGroup)?
            .appendingPathComponent("Incoming", isDirectory: true) else {
            finish()
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: incomingDirectory,
                withIntermediateDirectories: true
            )
            let fileURL = incomingDirectory.appendingPathComponent(
                "shared-image-\(UUID().uuidString).jpg",
                isDirectory: false
            )
            try data.write(to: fileURL, options: .atomic)
            var components = URLComponents(string: "ehviewer://share/image")
            components?.queryItems = [URLQueryItem(name: "path", value: fileURL.path)]
            guard let url = components?.url else {
                finish()
                return
            }
            openHostApp(url)
        } catch {
            finish()
        }
    }

    private func openHostApp(_ url: URL) {
        extensionContext?.open(url) { [weak self] _ in
            Task { @MainActor in self?.finish() }
        }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
