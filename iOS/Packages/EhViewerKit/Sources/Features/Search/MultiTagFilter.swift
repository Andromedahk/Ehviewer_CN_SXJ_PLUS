import SwiftUI

/// Compact selected-tag control used by the search form and other tag-aware screens.
public struct MultiTagFilter: View {
    public let tags: [String]
    public let title: String
    public let onRemove: (String) -> Void
    public let onChoose: () -> Void

    public init(
        tags: [String],
        title: String = "标签",
        onRemove: @escaping (String) -> Void,
        onChoose: @escaping () -> Void
    ) {
        self.tags = tags
        self.title = title
        self.onRemove = onRemove
        self.onChoose = onChoose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: "tag")
                Spacer()
                Button("选择") { onChoose() }
                    .font(.subheadline.weight(.medium))
            }

            if tags.isEmpty {
                Text("未选择标签，可用标签选择器快速组合条件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(tags, id: \.self) { tag in
                            TagFilterChip(title: tag) { onRemove(tag) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }
}

private struct TagFilterChip: View {
    let title: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除标签 " + title)
        }
        .font(.caption)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.13), in: Capsule())
    }
}
