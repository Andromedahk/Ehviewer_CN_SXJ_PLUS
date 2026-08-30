import Foundation
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

/// Files-based archive intake. Imported files are copied into the app-managed Documents folder,
/// so reading remains available after the temporary Files permission expires.
public struct ArchiveDocumentImporterView: View {
    @Binding private var pendingURL: URL?
    @State private var isImporterPresented = false
    @State private var importedDocuments: [ArchiveDocument] = []
    @State private var errorMessage: String?

    public init(pendingURL: Binding<URL?> = .constant(nil)) {
        _pendingURL = pendingURL
    }

    public var body: some View {
        Group {
            if importedDocuments.isEmpty {
                ContentUnavailableView {
                    Label("暂无本地归档", systemImage: "archivebox")
                } description: {
                    Text("从 Files 导入 ZIP、CBZ、RAR、CBR 或 7z 文件。导入后会保存在 EhViewer 的资料库中。")
                } actions: {
                    Button("从 Files 导入", systemImage: "folder") {
                        isImporterPresented = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    Section {
                        ForEach(importedDocuments) { document in
                            HStack(spacing: 12) {
                                Image(systemName: "archivebox.fill")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(document.fileName)
                                        .lineLimit(2)
                                    Text("已导入 · \(document.format.title)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                            }
                            .padding(.vertical, 3)
                        }
                        .onDelete { offsets in
                            let removed = offsets.map { importedDocuments[$0] }
                            importedDocuments.remove(atOffsets: offsets)
                            for document in removed {
                                try? FileManager.default.removeItem(at: document.url)
                            }
                        }
                    } header: {
                        Text("本地资料")
                    }
                }
                .overlay(alignment: .bottom) {
                    Button("继续导入", systemImage: "plus") {
                        isImporterPresented = true
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.bottom, 16)
                }
            }
        }
        .navigationTitle("下载")
        .toolbar {
            ToolbarItem {
                Button("导入", systemImage: "folder") {
                    isImporterPresented = true
                }
                .accessibilityLabel("从 Files 导入压缩包")
            }
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: Self.supportedContentTypes,
            allowsMultipleSelection: true,
            onCompletion: handleFileImporterResult
        )
        .onChange(of: pendingURL) { _, url in
            guard let url else { return }
            pendingURL = nil
            importDocuments([url])
        }
        .alert("无法导入文件", isPresented: errorAlertBinding) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "请重新选择文件。")
        }
        .task {
            loadImportedDocuments()
        }
    }

    public static var supportedContentTypes: [UTType] {
        [
            .zip,
            UTType(filenameExtension: "cbz"),
            UTType(filenameExtension: "rar"),
            UTType(filenameExtension: "cbr"),
            UTType(filenameExtension: "7z")
        ].compactMap { $0 }
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func handleFileImporterResult(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            importDocuments(urls)
        case let .failure(error):
            guard (error as NSError).code != NSUserCancelledError else { return }
            errorMessage = "Files 没有返回可用文件，请重试。"
        }
    }

    private func importDocuments(_ urls: [URL]) {
        guard let destinationDirectory = Self.destinationDirectory else {
            errorMessage = "无法创建 EhViewer 的本地资料目录。"
            return
        }

        var imported: [ArchiveDocument] = []
        var failures: [String] = []
        for url in urls {
            do {
                imported.append(try ArchiveReader.importDocument(
                    from: url,
                    destinationDirectory: destinationDirectory
                ))
            } catch let error as ArchiveReaderError {
                failures.append(Self.message(for: error, fileName: url.lastPathComponent))
            } catch {
                failures.append("\(url.lastPathComponent)：导入失败。")
            }
        }

        importedDocuments.append(contentsOf: imported)
        importedDocuments = ArchiveReader.documents(
            in: destinationDirectory
        )
        if !failures.isEmpty {
            errorMessage = failures.joined(separator: "\n")
        }
    }

    private func loadImportedDocuments() {
        guard let destinationDirectory = Self.destinationDirectory else { return }
        importedDocuments = ArchiveReader.documents(in: destinationDirectory)
    }

    private static var destinationDirectory: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("EhViewer Downloads", isDirectory: true)
            .appendingPathComponent("Imported Archives", isDirectory: true)
    }

    private static func message(for error: ArchiveReaderError, fileName: String) -> String {
        switch error {
        case .unsupportedFormat:
            "\(fileName)：不支持的归档格式。"
        case .notFound:
            "\(fileName)：文件已不存在。"
        case .notReadable:
            "\(fileName)：没有读取权限。"
        case .destinationUnavailable:
            "\(fileName)：无法写入本地资料库。"
        case .copyFailed:
            "\(fileName)：复制失败，可能是文件已存在或空间不足。"
        }
    }
}
