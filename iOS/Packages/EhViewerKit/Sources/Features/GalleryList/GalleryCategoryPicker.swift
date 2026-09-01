import Domain
import SwiftUI

public struct GalleryCategoryPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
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
                        Toggle(isOn: binding(for: category)) {
                            Label {
                                Text(AppLocalization.string(
                                    GalleryCategoryPresentation.localizationKey(for: category),
                                    locale: locale
                                ))
                            } icon: {
                                Image(systemName: GalleryCategoryPresentation.systemImage(for: category))
                            }
                        }
                    }
                } footer: {
                    Text(AppLocalization.format(
                        .categorySelectedWithMask,
                        locale: locale,
                        draft.count
                    ))
                }
            }
            .navigationTitle(AppLocalization.string(.categoryFilter, locale: locale))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                        Button(AppLocalization.string(.actionCancel, locale: locale)) { dismiss() }
                }
                ToolbarItem {
                    Menu {
                        Button(AppLocalization.string(.actionAll, locale: locale)) {
                            draft = Set(GalleryCategory.allCases)
                        }
                        Button(AppLocalization.string(.actionClearAll, locale: locale)) {
                            draft.removeAll()
                        }
                    } label: {
                        Label {
                            AppText(.actionSelect)
                        } icon: {
                            Image(systemName: "checklist")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string(.actionApply, locale: locale)) {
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
            set: { selected in
                if selected {
                    draft.insert(category)
                } else {
                    draft.remove(category)
                }
            }
        )
    }
}
