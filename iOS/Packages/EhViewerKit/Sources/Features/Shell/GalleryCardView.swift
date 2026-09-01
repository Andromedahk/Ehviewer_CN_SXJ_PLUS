import Domain
import SwiftUI

public struct GalleryCardView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public enum Layout: Sendable {
        case list
        case grid
    }

    private let gallery: Gallery
    private let layout: Layout
    private let showsReadProgress: Bool
    private let showsPageCount: Bool
    private let onSelect: (() -> Void)?
    @AppStorage("show_title") private var showsTitle = true
    @AppStorage("show_japanese_title") private var showsJapaneseTitle = false
    @AppStorage("show_thumbnails") private var showsThumbnail = true
    @AppStorage("show_read_progress") private var showReadProgressSetting = true
    @AppStorage("show_gallery_pages") private var showPageCountSetting = true
    @AppStorage("thumbnail_size") private var thumbnailSizeValue = ThumbnailSizeSetting.medium.rawValue

    public init(
        gallery: Gallery,
        layout: Layout = .list,
        showsReadProgress: Bool = true,
        showsPageCount: Bool = true,
        onSelect: (() -> Void)? = nil
    ) {
        self.gallery = gallery
        self.layout = layout
        self.showsReadProgress = showsReadProgress
        self.showsPageCount = showsPageCount
        self.onSelect = onSelect
    }

    public var body: some View {
        Button(action: { onSelect?() }) {
            cardContent
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(displayTitle)
        .accessibilityValue(accessibilityMetadata)
        .accessibilityHint(AppLocalization.string(.galleryOpenDetail, locale: locale))
    }

    @ViewBuilder
    private var cardContent: some View {
        switch layout {
        case .list:
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    if showsThumbnail {
                        thumbnail(width: nil, height: thumbnailHeight(for: .list) * 1.35)
                    }
                    metadata
                }
                .padding(.vertical, 8)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    if showsThumbnail {
                        thumbnail(width: 82, height: thumbnailHeight(for: .list))
                    }
                    metadata
                }
                .padding(.vertical, 6)
            }
        case .grid:
            VStack(alignment: .leading, spacing: 8) {
                if showsThumbnail {
                    thumbnail(width: nil, height: thumbnailHeight(for: .grid))
                }
                metadata
            }
            .padding(10)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func thumbnail(width: CGFloat?, height: CGFloat) -> some View {
        Group {
            if let thumb = gallery.thumb, let url = URL(string: thumb) {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut)) { phase in
                    switch phase {
                    case .empty:
                        placeholder
                            .overlay { ProgressView() }
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .failure:
                        placeholder
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(maxWidth: width == nil ? .infinity : nil)
        .frame(width: width, height: height)
        .clipped()
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            Image(systemName: "photo.on.rectangle.angled")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsTitle {
                Text(displayTitle)
                    .font(layout == .grid ? .subheadline.weight(.semibold) : .headline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : (layout == .grid ? 2 : 3))
                    .multilineTextAlignment(.leading)
            }

            HStack(spacing: 6) {
                Text(GalleryCategoryPresentation.title(for: gallery.category, locale: locale))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(GalleryCategoryPresentation.foregroundColor(for: gallery.category))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        GalleryCategoryPresentation.color(for: gallery.category),
                        in: Capsule()
                    )

                if let posted = gallery.posted, !posted.isEmpty {
                    Text(posted)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let uploader = gallery.uploader, !uploader.isEmpty {
                Label(uploader, systemImage: "person")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                if showsPageCount, showPageCountSetting, gallery.pages > 0 {
                    Label {
                        Text(AppLocalization.format(.galleryPages, locale: locale, gallery.pages))
                    } icon: {
                        Image(systemName: AppIcon.reader.systemName)
                    }
                }
                if gallery.rating > 0 {
                    Label {
                        Text(AppLocalization.format(.galleryRating, locale: locale, gallery.rating))
                    } icon: {
                        Image(systemName: "star.fill")
                    }
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if showsReadProgress, showReadProgressSetting {
                ReadProgressView(gallery: gallery)
            }

            if !displayTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(displayTags.prefix(3), id: \.self) { tag in
                            Text(tag)
                                .font(.caption2)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var displayTags: [String] {
        gallery.simpleTags ?? gallery.tgList ?? []
    }

    private var displayTitle: String {
        if showsJapaneseTitle, let titleJpn = gallery.titleJpn, !titleJpn.isEmpty {
            return titleJpn
        }
        return gallery.title ?? AppLocalization.string(.galleryUntitled, locale: locale)
    }

    private var accessibilityMetadata: String {
        var values = [
            AppLocalization.format(
                .accessibilityCategory,
                locale: locale,
                GalleryCategoryPresentation.title(for: gallery.category, locale: locale)
            )
        ]
        if gallery.pages > 0 {
            values.append(AppLocalization.format(.galleryPages, locale: locale, gallery.pages))
        }
        if gallery.rating > 0 {
            values.append(AppLocalization.format(.galleryRating, locale: locale, gallery.rating))
        }
        if gallery.spanIndex > 0, gallery.pages > 0 {
            values.append(AppLocalization.format(
                .galleryReadProgress,
                locale: locale,
                gallery.spanIndex,
                gallery.pages
            ))
        }
        if !displayTags.isEmpty {
            values.append(displayTags.prefix(3).joined(separator: ", "))
        }
        return values.joined(separator: ", ")
    }

    private func thumbnailHeight(for layout: Layout) -> CGFloat {
        let baseHeight: CGFloat = layout == .list ? 108 : 190
        switch ThumbnailSizeSetting(rawValue: thumbnailSizeValue) ?? .medium {
        case .small: return baseHeight * 0.8
        case .medium: return baseHeight
        case .large: return baseHeight * 1.2
        }
    }
}

private struct ReadProgressView: View {
    @Environment(\.locale) private var locale

    let gallery: Gallery

    var body: some View {
        if gallery.pages > 0, gallery.spanIndex > 0 {
                ProgressView(value: Double(gallery.spanIndex), total: Double(gallery.pages))
                .tint(.accentColor)
                .accessibilityLabel(AppLocalization.string(.accessibilityGalleryProgress, locale: locale))
                .accessibilityValue(AppLocalization.format(
                    .galleryReadProgress,
                    locale: locale,
                    gallery.spanIndex,
                    gallery.pages
                ))
        }
    }
}
