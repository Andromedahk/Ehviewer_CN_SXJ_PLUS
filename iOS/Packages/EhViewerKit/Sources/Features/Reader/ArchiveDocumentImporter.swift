import Domain
import Foundation
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

/// Files-based local gallery intake. Files and folders are copied into app-managed storage before
/// they are opened, so the reader does not depend on a temporary security-scoped permission.
public struct ArchiveDocumentImporterView: View {
    @Binding private var pendingURL: URL?
    private let library: any LocalGalleryLibrary
    private let configuration: ReaderConfiguration

    @State private var isImporterPresented = false
    @State private var importedDocuments: [ArchiveDocument] = []
    @State private var selectedDocument: ArchiveDocument?
    @State private var isWorking = false
    @State private var errorMessage: String?

    public init(
        library: any LocalGalleryLibrary,
        configuration: ReaderConfiguration,
        pendingURL: Binding<URL?> = .constant(nil)
    ) {
        self.library = library
        self.configuration = configuration
        _pendingURL = pendingURL
    }

    public var body: some View {
        Group {
            if importedDocuments.isEmpty, !isWorking {
                ContentUnavailableView {
                    Label("暂无本地图库", systemImage: "books.vertical")
                } description: {
                    Text("从 Files 导入图片文件夹、ZIP、CBZ、RAR、CBR 或 7z。导入完成后可直接阅读。")
                } actions: {
                    importButton
                }
            } else {
                List {
                    if isWorking {
                        Section {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("正在检查并导入…")
                            }
                        }
                    }

                    Section("本地资料") {
                        ForEach(importedDocuments) { document in
                            Button {
                                selectedDocument = document
                            } label: {
                                documentRow(document)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete(perform: deleteDocuments)
                    }
                }
                .overlay(alignment: .bottom) {
                    importButton
                        .padding(.bottom, 16)
                }
            }
        }
        .navigationTitle("本地阅读")
        .toolbar {
            ToolbarItem {
                Button("导入", systemImage: "folder.badge.plus") {
                    isImporterPresented = true
                }
                .disabled(isWorking)
                .accessibilityLabel("从 Files 导入文件夹或压缩包")
            }
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: Self.supportedContentTypes,
            allowsMultipleSelection: true,
            onCompletion: handleFileImporterResult
        )
        .navigationDestination(item: $selectedDocument) { document in
            LocalGalleryReaderDestination(
                document: document,
                library: library,
                configuration: configuration
            )
        }
        .onChange(of: pendingURL) { _, url in
            guard let url else { return }
            pendingURL = nil
            importDocuments([url], opensSingleResult: true)
        }
        .alert("无法完成操作", isPresented: errorAlertBinding) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "请重新选择文件。")
        }
        .task {
            await loadImportedDocuments()
        }
        .refreshable {
            await loadImportedDocuments()
        }
    }

    public static var supportedContentTypes: [UTType] {
        [
            .folder,
            .zip,
            UTType(filenameExtension: "cbz"),
            UTType(filenameExtension: "rar"),
            UTType(filenameExtension: "cbr"),
            UTType(filenameExtension: "7z")
        ].compactMap { $0 }
    }

    private var importButton: some View {
        Button("从 Files 导入", systemImage: "folder.badge.plus") {
            isImporterPresented = true
        }
        .buttonStyle(.borderedProminent)
        .disabled(isWorking)
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func documentRow(_ document: ArchiveDocument) -> some View {
        HStack(spacing: 12) {
            Image(systemName: document.format == .directory ? "folder.fill" : "archivebox.fill")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(document.fileName)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text("已导入 · \(document.format.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
    }

    private func handleFileImporterResult(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            importDocuments(urls, opensSingleResult: urls.count == 1)
        case let .failure(error):
            guard (error as NSError).code != NSUserCancelledError else { return }
            errorMessage = "Files 没有返回可用文件，请重试。"
        }
    }

    private func importDocuments(_ urls: [URL], opensSingleResult: Bool) {
        guard !urls.isEmpty, !isWorking else { return }
        isWorking = true
        Task { @MainActor in
            var imported: [ArchiveDocument] = []
            var failures: [String] = []
            for url in urls {
                do {
                    imported.append(try await library.importDocument(from: url))
                } catch {
                    failures.append(Self.message(for: error, fileName: url.lastPathComponent))
                }
            }
            importedDocuments = await library.documents()
            isWorking = false
            if opensSingleResult, imported.count == 1, failures.isEmpty {
                selectedDocument = imported[0]
            }
            if !failures.isEmpty {
                errorMessage = failures.joined(separator: "\n")
            }
        }
    }

    private func deleteDocuments(at offsets: IndexSet) {
        let removed = offsets.map { importedDocuments[$0] }
        Task { @MainActor in
            var failures: [String] = []
            for document in removed {
                do {
                    try await library.delete(document)
                } catch {
                    failures.append(Self.message(for: error, fileName: document.fileName))
                }
            }
            importedDocuments = await library.documents()
            if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        }
    }

    private func loadImportedDocuments() async {
        importedDocuments = await library.documents()
    }

    private static func message(for error: any Error, fileName: String) -> String {
        let prefix = fileName.isEmpty ? "所选项目" : fileName
        guard let appError = error as? AppError else { return "\(prefix)：操作失败。" }
        let presentation = ErrorPresenter.presentation(for: appError)
        return "\(prefix)：\(presentation.message)"
    }
}

private struct LocalGalleryReaderDestination: View {
    let document: ArchiveDocument
    let library: any LocalGalleryLibrary
    let configuration: ReaderConfiguration

    @State private var reader: LocalGalleryReader?
    @State private var error: AppError?

    var body: some View {
        Group {
            if let reader {
                ReaderView(
                    gallery: reader.gallery,
                    session: reader.session,
                    configuration: configuration
                )
            } else if let error {
                ErrorPlaceholderView(error: error) {
                    self.error = nil
                    Task { await open() }
                }
            } else {
                ProgressView("正在检查本地图库…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(document.url.deletingPathExtension().lastPathComponent)
        .task { await open() }
    }

    private func open() async {
        guard reader == nil, error == nil else { return }
        do {
            reader = try await library.open(document)
        } catch let appError as AppError {
            self.error = appError
        } catch is CancellationError {
            self.error = .cancelled
        } catch {
            self.error = .file(.corrupt)
        }
    }
}
