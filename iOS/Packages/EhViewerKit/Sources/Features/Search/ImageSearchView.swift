import Domain
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

public struct ImageSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pickerItem: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var fileName = "image.jpg"
    @State private var mimeType = "image/jpeg"
    @State private var useSimilarityScan = true
    @State private var onlySearchCovers = false
    @State private var showExpunged = false
    @State private var isImporting = false
    @State private var importError: String?

    private let onSearch: (GalleryImageSearchRequest) -> Void

    public init(onSearch: @escaping (GalleryImageSearchRequest) -> Void) {
        self.onSearch = onSearch
    }

    public var body: some View {
        let pickerTitle = imageData == nil ? "选择图片" : "重新选择图片"
        NavigationStack {
            Form {
                Section("图片") {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label(pickerTitle, systemImage: "photo")
                    }
                    if isImporting {
                        ProgressView("正在读取图片…")
                    } else if let imageData {
                        LabeledContent("已选择", value: ByteCountFormatter.string(
                            fromByteCount: Int64(imageData.count),
                            countStyle: .file
                        ))
                        Text(fileName)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let importError {
                        Text(importError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section("搜索选项") {
                    Toggle("启用相似度扫描", isOn: $useSimilarityScan)
                    Toggle("仅搜索封面", isOn: $onlySearchCovers)
                    Toggle("包含已删除图库", isOn: $showExpunged)
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        Label("开始图片搜索", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(imageData == nil || isImporting)
                } footer: {
                    Text("图片会直接上传到当前站点，仅用于本次搜索；恢复分页时不会保存或重新上传图片。")
                }
            }
            .navigationTitle("图片搜索")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onChange(of: pickerItem) { _, item in
                importImage(from: item)
            }
        }
    }

    private func importImage(from item: PhotosPickerItem?) {
        guard let item else { return }
        isImporting = true
        importError = nil
        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self), !data.isEmpty else {
                    throw ImageImportError.emptyData
                }
                let type = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
                await MainActor.run {
                    imageData = data
                    let extensionName = type?.preferredFilenameExtension ?? "jpg"
                    fileName = "image." + extensionName
                    mimeType = type?.preferredMIMEType ?? "application/octet-stream"
                    isImporting = false
                }
            } catch {
                await MainActor.run {
                    imageData = nil
                    importError = "无法读取所选图片，请重新选择。"
                    isImporting = false
                }
            }
        }
    }

    private func submit() {
        guard let imageData else { return }
        let request = GalleryImageSearchRequest(
            imageData: imageData,
            fileName: fileName,
            mimeType: mimeType,
            useSimilarityScan: useSimilarityScan,
            onlySearchCovers: onlySearchCovers,
            showExpunged: showExpunged
        )
        guard request.validationMessage == nil else { return }
        onSearch(request)
        dismiss()
    }
}

private enum ImageImportError: Error {
    case emptyData
}
