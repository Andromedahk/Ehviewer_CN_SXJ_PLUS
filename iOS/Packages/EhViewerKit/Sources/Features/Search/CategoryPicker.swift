import Domain
import SwiftUI

/// Search-specific category picker. It keeps category selection separate from the browser's
/// live filter sheet so a search is only changed after the user confirms it.
public struct CategoryPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Set<GalleryCategory>

    private let onApply: (Set<GalleryCategory>) -> Void

    public init(
        selection: Set<GalleryCategory>,
        onApply: @escaping (Set<GalleryCategory>) -> Void
    ) {
        _draft = State(initialValue: selection)
        self.onApply = onApply
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(GalleryCategory.allCases, id: \.self) { category in
                        Toggle(category.searchTitle, isOn: binding(for: category))
                    }
                } footer: {
                    Text("已选择 " + String(draft.count) + " 个分类")
                }
            }
            .navigationTitle("选择分类")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem {
                    Menu {
                        Button("全选") { draft = Set(GalleryCategory.allCases) }
                        Button("全部清空") { draft.removeAll() }
                    } label: {
                        Label("选择", systemImage: "checklist")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply(draft)
                        dismiss()
                    }
                }
            }
        }
    }

    private func binding(for category: GalleryCategory) -> Binding<Bool> {
        Binding(
            get: { draft.contains(category) },
            set: { isSelected in
                if isSelected {
                    draft.insert(category)
                } else {
                    draft.remove(category)
                }
            }
        )
    }
}

private extension GalleryCategory {
    var searchTitle: String {
        switch self {
        case .misc: "其他"
        case .doujinshi: "同人志"
        case .manga: "漫画"
        case .artistCG: "画师 CG"
        case .gameCG: "游戏 CG"
        case .imageSet: "图集"
        case .cosplay: "Cosplay"
        case .asianPorn: "亚洲写真"
        case .nonH: "非 H"
        case .western: "西方"
        }
    }
}
