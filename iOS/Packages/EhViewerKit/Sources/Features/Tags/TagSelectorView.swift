import Domain
import SwiftUI

public struct TagSelectorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var draft: Set<String>
    @State private var expandedGroups: Set<String>
    @State private var showsTranslations: Bool

    private let groups: [GalleryTagGroup]
    private let translations: [String: String]
    private let onApply: (Set<String>) -> Void

    public init(
        groups: [GalleryTagGroup],
        selection: Set<String> = [],
        translations: [String: String] = SearchTagCatalog.localTranslations,
        onApply: @escaping (Set<String>) -> Void
    ) {
        self.groups = groups
        self.translations = translations
        _draft = State(initialValue: selection)
        _expandedGroups = State(initialValue: Set(groups.indices.map { Self.groupID(groups[$0], index: $0) }))
        _showsTranslations = State(initialValue: !translations.isEmpty)
        self.onApply = onApply
    }

    public var body: some View {
        NavigationStack {
            List {
                if !draft.isEmpty {
                    Section {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(draft.sorted(), id: \.self) { tag in
                                    selectedChip(tag)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .scrollIndicators(.hidden)
                    } header: {
                        AppText(.tagsSelected)
                    }
                }

                Section {
                    Toggle(isOn: $showsTranslations) {
                        AppText(.tagsShowTranslations)
                    }
                }

                ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                    let id = Self.groupID(group, index: index)
                    DisclosureGroup(
                        isExpanded: binding(for: id),
                        content: {
                            LazyVGrid(
                                columns: [GridItem(
                                    .adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 210 : 130),
                                    spacing: 8
                                )],
                                spacing: 8
                            ) {
                                ForEach(group.tags, id: \.self) { tag in
                                    tagButton(tag)
                                }
                            }
                            .padding(.vertical, 6)
                        },
                        label: {
                            HStack {
                                Text(groupTitle(group))
                                Spacer()
                                Text("\(group.count)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    )
                }
            }
            .navigationTitle(AppLocalization.string(.tagsTitle, locale: locale))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalization.string(.actionCancel, locale: locale)) { dismiss() }
                }
                ToolbarItem {
                    Menu {
                        Button(AppLocalization.string(.tagsExpandAll, locale: locale)) {
                            expandedGroups = Set(groups.indices.map { Self.groupID(groups[$0], index: $0) })
                        }
                        Button(AppLocalization.string(.tagsCollapseAll, locale: locale)) {
                            expandedGroups.removeAll()
                        }
                        Button(AppLocalization.string(.tagsClearSelection, locale: locale)) {
                            draft.removeAll()
                        }
                    } label: {
                        Label {
                            AppText(.actionMore)
                        } icon: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string(.actionConfirmSearch, locale: locale)) {
                        onApply(draft)
                        dismiss()
                    }
                }
            }
        }
    }

    private func tagButton(_ tag: String) -> some View {
        let selected = draft.contains(tag)
        return Button {
            if selected {
                draft.remove(tag)
            } else {
                draft.insert(tag)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                VStack(alignment: .leading, spacing: 1) {
                    Text(displayName(for: tag))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    if showsTranslations, let translation = translations[tag], translation != tag {
                        Text(tag)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 10)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayName(for: tag))
        .accessibilityValue(AppLocalization.string(
            selected ? .tagsSelectedValue : .tagsNotSelectedValue,
            locale: locale
        ))
    }

    private func selectedChip(_ tag: String) -> some View {
        HStack(spacing: 5) {
            Text(displayName(for: tag)).lineLimit(1)
            Button {
                draft.remove(tag)
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AppLocalization.format(
                .accessibilityRemoveTag,
                locale: locale,
                displayName(for: tag)
            ))
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.13), in: Capsule())
        .accessibilityElement(children: .contain)
    }

    private func displayName(for tag: String) -> String {
        showsTranslations ? (translations[tag] ?? tag) : tag
    }

    private func groupTitle(_ group: GalleryTagGroup) -> String {
        switch group.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "语言": AppLocalization.string(.tagsGroupLanguage, locale: locale)
        case "女性": AppLocalization.string(.tagsGroupFemale, locale: locale)
        case "男性": AppLocalization.string(.tagsGroupMale, locale: locale)
        case "类别": AppLocalization.string(.tagsGroupCategory, locale: locale)
        case "其他": AppLocalization.string(.tagsGroupOther, locale: locale)
        default: group.groupName ?? AppLocalization.string(.tagsUncategorized, locale: locale)
        }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expandedGroups.contains(id) },
            set: { isExpanded in
                if isExpanded { expandedGroups.insert(id) }
                else { expandedGroups.remove(id) }
            }
        )
    }

    private static func groupID(_ group: GalleryTagGroup, index: Int) -> String {
        group.groupName ?? "group-\(index)"
    }
}
