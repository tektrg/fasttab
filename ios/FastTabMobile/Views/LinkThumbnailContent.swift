import SwiftUI

/// The picture for a saved link: the site image (with play / Shorts overlays), else a text
/// tile for an X or Reddit post without media, else a letter placeholder. Shared by the
/// Read tab's cards (`ReadingFeedCardView`) and the "View all" rows (`LinkLibraryRow`).
/// Fills whatever frame the caller gives it.
struct LinkThumbnailContent: View {
    let preview: LinkPreview?
    let isLoading: Bool
    let domain: String

    var body: some View {
        if let preview, let image = preview.image {
            LinkCardImageView(image: image, preview: preview)
        } else if let preview, preview.site == .x || preview.site == .reddit,
                  let snippet = preview.snippetText, !snippet.isEmpty {
            LinkCardTextTileView(preview: preview, text: snippet)
        } else {
            ZStack {
                DS.Palette.surfaceMuted

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    // Designed fallback (no picture, or one that can't fill: favicon, logo,
                    // strip): the site's letter and name, scaled to the frame, never a tiny icon.
                    GeometryReader { geo in
                        VStack(spacing: DS.Space.xs) {
                            Text(domain.prefix(1).uppercased())
                                .font(.system(size: max(18, min(geo.size.width, geo.size.height) * 0.38), weight: .bold, design: .rounded)) // indie-design: allow (scales with the tile)
                                .foregroundStyle(DS.Style.tertiary)
                            if geo.size.width > 140 {
                                Text(domain)
                                    .font(DS.Font.meta)
                                    .foregroundStyle(DS.Style.tertiary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .accessibilityHidden(true)
                }
            }
        }
    }
}
