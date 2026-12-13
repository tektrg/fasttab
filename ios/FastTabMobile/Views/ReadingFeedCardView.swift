import SwiftUI
import UIKit
import FastTabSync

public struct ReadingFeedCardView: View {
    public let title: String
    public let url: URL
    public let domain: String
    public let badgeText: String
    public let badgeTint: Color
    public let badgeIcon: String?
    public let subtitle: String?
    /// Reading scroll progress [0.0 – 1.0]. When > 0, shows a thin progress bar at the bottom.
    public let readingProgress: Double
    public let deleteTitle: String
    public let deleteIcon: String
    public let onSelect: () -> Void
    public let onOpenOnMac: (() -> Void)?
    public let onSaveToBookmarks: (() -> Void)?
    /// Menu label for `onSaveToBookmarks` ("Move to Bookmarks" on FastTab List items).
    public let saveToBookmarksTitle: String
    /// "Read Later": adds the link to the FastTab List (bookmarks only).
    public let onReadLater: (() -> Void)?
    public let onDelete: (() -> Void)?
    /// Emerging-only: "this isn't something I'd read" — offered as two
    /// choices (just this link, or the whole website) rather than a single
    /// destructive delete, since it's teaching the feed, not removing data.
    public let onMarkNotARead: ((_ wholeWebsite: Bool) -> Void)?
    /// Times read to the end; a small "Read 3×" chip on the thumbnail when > 0.
    public let readCount: Int
    /// Menu shows "Remove from Read Again" instead of "Read Again".
    public let isReadAgain: Bool
    /// "Read Again" / "Remove from Read Again"; nil hides the item.
    public let onToggleReadAgain: (() -> Void)?

    @State private var preview: LinkPreview?
    @State private var isLoadingPreview: Bool = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Thumbnail shape: 16:10, wide enough for video frames, tall enough for article art.
    static let thumbnailAspectRatio: CGFloat = 16.0 / 10.0

    public init(
        title: String,
        url: URL,
        domain: String,
        badgeText: String,
        badgeTint: Color = DS.Tint.action,
        badgeIcon: String? = nil,
        subtitle: String? = nil,
        readingProgress: Double = 0.0,
        deleteTitle: String = "Delete Link",
        deleteIcon: String = "trash",
        onSelect: @escaping () -> Void,
        onOpenOnMac: (() -> Void)? = nil,
        onSaveToBookmarks: (() -> Void)? = nil,
        saveToBookmarksTitle: String = "Save to Bookmarks",
        onReadLater: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onMarkNotARead: ((_ wholeWebsite: Bool) -> Void)? = nil,
        readCount: Int = 0,
        isReadAgain: Bool = false,
        onToggleReadAgain: (() -> Void)? = nil
    ) {
        self.title = title
        self.url = url
        self.domain = domain
        self.badgeText = badgeText
        self.badgeTint = badgeTint
        self.badgeIcon = badgeIcon
        self.subtitle = subtitle
        self.readingProgress = readingProgress
        self.deleteTitle = deleteTitle
        self.deleteIcon = deleteIcon
        self.onSelect = onSelect
        self.onOpenOnMac = onOpenOnMac
        self.onSaveToBookmarks = onSaveToBookmarks
        self.saveToBookmarksTitle = saveToBookmarksTitle
        self.onReadLater = onReadLater
        self.onDelete = onDelete
        self.onMarkNotARead = onMarkNotARead
        self.readCount = readCount
        self.isReadAgain = isReadAgain
        self.onToggleReadAgain = onToggleReadAgain
    }

    public var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelect()
        } label: {
            // Article card (X-article look): full-bleed hero that fades into the warm card fill,
            // then source line, bold title, two-line summary. No image → title-first, no gap.
            VStack(alignment: .leading, spacing: 0) {
                if layout.variant == .hero {
                    Color.clear
                        .aspectRatio(Self.thumbnailAspectRatio, contentMode: .fit)
                        .overlay { thumbnailView }
                        .clipped()
                        .overlay(alignment: .bottom) { heroFade }
                        .overlay(alignment: .topTrailing) { readCountChip }
                }

                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    if let source = layout.source {
                        HStack(spacing: DS.Space.xs) {
                            FaviconView(url: url.absoluteString, fallbackTint: DS.Palette.articleCardSummary)
                            Text(source)
                                .font(DS.Font.meta)
                                .foregroundStyle(DS.Palette.articleCardSummary)
                                .lineLimit(1)
                        }
                    }

                    Text(displayTitle)
                        .font(DS.Font.articleTitle)
                        .foregroundStyle(DS.Style.primary)
                        .lineLimit(layout.titleLineLimit)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let summary = layout.summary {
                        Text(summary)
                            .font(DS.Font.articleSummary)
                            .foregroundStyle(DS.Palette.articleCardSummary)
                            .lineLimit(ArticleCardLayout.summaryLineLimit)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !badgeText.isEmpty {
                        DSTag(badgeText, tint: badgeTint, systemImage: badgeIcon)
                            .padding(.top, DS.Space.xxs)
                    }
                }
                .padding(.horizontal, DS.Space.lg)
                .padding(.bottom, DS.Space.lg)
                // Hero: the source line sits on the fade, like the reference card.
                .padding(.top, layout.variant == .hero ? -DS.Space.lg : DS.Space.lg)
                .frame(maxWidth: .infinity, alignment: .leading)

                // Reading progress along the card's bottom edge (both variants).
                progressBar
            }
            .background(DS.Palette.articleCard)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.articleCard, style: .continuous))
            .overlay {
                if DS.Palette.showsArticleCardOutline {
                    RoundedRectangle(cornerRadius: DS.Radius.articleCard, style: .continuous)
                        .strokeBorder(DS.Palette.articleCardBorder, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.articleCard, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityValue(ReadProgressText.line(progress: readingProgress, readCount: readCount) ?? "")
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: DS.Radius.articleCard, style: .continuous))
        .contextMenu {
            Button {
                onSelect()
            } label: {
                Label("Read Article", systemImage: "newspaper")
            }

            Link(destination: url) {
                Label("Open in Safari", systemImage: "safari")
            }

            if let onOpenOnMac {
                Button {
                    onOpenOnMac()
                } label: {
                    Label("Open on Mac", systemImage: "laptopcomputer")
                }
            }

            if let onSaveToBookmarks {
                Button {
                    onSaveToBookmarks()
                } label: {
                    Label(saveToBookmarksTitle, systemImage: "bookmark.badge.plus")
                }
            }

            if let onReadLater {
                Button {
                    onReadLater()
                } label: {
                    Label("Read Later", systemImage: "eyeglasses")
                }
            }

            if let onToggleReadAgain {
                Button {
                    onToggleReadAgain()
                } label: {
                    Label(ReadAgainLabel.title(isReadAgain: isReadAgain), systemImage: ReadAgainLabel.icon(isReadAgain: isReadAgain))
                }
            }

            ShareLink(item: url) {
                Label("Share Link", systemImage: "square.and.arrow.up")
            }

            Button {
                UIPasteboard.general.url = url
            } label: {
                Label("Copy Link", systemImage: "doc.on.doc")
            }

            if let onMarkNotARead {
                Divider()
                Menu {
                    Button {
                        onMarkNotARead(false)
                    } label: {
                        Label("This Link", systemImage: "link")
                    }
                    Button {
                        onMarkNotARead(true)
                    } label: {
                        Label("This Website", systemImage: "globe")
                    }
                } label: {
                    Label("Not a Read", systemImage: "hand.thumbsdown")
                }
            }

            if let onDelete {
                Divider()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label(deleteTitle, systemImage: deleteIcon)
                }
            }
        }
        .readerZoomSource(url: url)
        .task(id: url) {
            isLoadingPreview = true
            preview = await LinkPreviewLoader.shared.preview(for: url)
            isLoadingPreview = false
        }
    }

    private var displayTitle: String {
        LinkPreview.cardTitle(storedTitle: title, preview: preview)
    }

    private var layout: ArticleCardLayout {
        ArticleCardLayout(
            hasImage: preview?.image != nil,
            isLoading: isLoadingPreview,
            siteSubtitle: preview?.siteSubtitle,
            domain: domain,
            snippet: preview?.snippetText ?? subtitle,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    /// Bottom of the hero melts into the card fill (same token), so there is no hard image edge.
    private var heroFade: some View {
        LinearGradient(
            stops: [
                .init(color: DS.Palette.articleCard.opacity(0), location: 0.45),
                .init(color: DS.Palette.articleCard, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
    }

    /// Reading progress: a thin accent strip along the bottom edge of the thumbnail.
    @ViewBuilder
    private var progressBar: some View {
        if readingProgress > 0.01 {
            GeometryReader { geo in
                Rectangle()
                    .fill(DS.Tint.action)
                    .frame(width: geo.size.width * min(readingProgress, 1), height: 3)
            }
            .frame(height: 3)
            .background(DS.Palette.progressBarTrack)
        }
    }

    /// "Read 3×" on the thumbnail's corner, the same wording as the View all rows.
    @ViewBuilder
    private var readCountChip: some View {
        if let text = ReadProgressText.readCount(readCount) {
            Text(text)
                .font(DS.Font.tag)
                .foregroundStyle(DS.Palette.onImage)
                .padding(.horizontal, DS.Space.xs)
                .padding(.vertical, 2)
                .background(DS.Palette.imageScrim, in: Capsule())
                .padding(DS.Space.xs)
                .accessibilityHidden(true)
        }
    }

    private var thumbnailView: some View {
        LinkThumbnailContent(preview: preview, isLoading: isLoadingPreview, domain: domain)
    }
}
