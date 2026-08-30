import Domain
import SwiftUI

public struct AdvancedSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isEnabled: Bool
    @State private var draft: SearchAdvancedOptions

    private let onApply: (SearchAdvancedOptions?) -> Void

    public init(
        selection: SearchAdvancedOptions?,
        onApply: @escaping (SearchAdvancedOptions?) -> Void
    ) {
        _isEnabled = State(initialValue: selection != nil)
        _draft = State(initialValue: selection ?? .default)
        self.onApply = onApply
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("启用高级搜索", isOn: $isEnabled)
                } footer: {
                    Text("关闭后不会向服务器发送高级筛选参数。")
                }

                Section("搜索范围") {
                    Toggle("图库标题", isOn: $draft.searchGalleryTitle)
                    Toggle("图库标签", isOn: $draft.searchGalleryTags)
                    Toggle("图库描述", isOn: $draft.searchGalleryDescription)
                    Toggle("种子文件名", isOn: $draft.searchTorrentFilenames)
                }

                Section("结果筛选") {
                    Toggle("只显示有种子的图库", isOn: $draft.onlyShowGalleriesWithTorrents)
                    Toggle("搜索低权重标签", isOn: $draft.searchLowWeightTags)
                    Toggle("搜索被反对的标签", isOn: $draft.searchDownvotedTags)
                    Toggle("包含已删除图库", isOn: $draft.searchExpungedGalleries)
                }

                Section("关闭默认过滤") {
                    Toggle("语言过滤", isOn: $draft.disableDefaultFilterLanguage)
                    Toggle("上传者过滤", isOn: $draft.disableDefaultFilterUploader)
                    Toggle("标签过滤", isOn: $draft.disableDefaultFilterTags)
                }
            }
            .disabled(!isEnabled)
            .navigationTitle("高级搜索")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply(isEnabled ? draft : nil)
                        dismiss()
                    }
                }
            }
        }
    }
}
