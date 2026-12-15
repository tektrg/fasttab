import SwiftUI

/// What the reader shows from the first frame of its open (zoom) animation until the web page
/// has laid out, placed the saved position and painted (`ReaderViewModel.isPageShown`): the
/// article's title and site on the reader's own background, with text-line skeletons. Without
/// it the zoom grew a blank sheet (a WKWebView paints nothing for ~0.5 s).
struct ReaderOpeningPlaceholder: View {
    let title: String
    let site: String
    let theme: ReaderResolvedTheme
    /// Shown under the lines while the article is still being fetched (not for a cached one).
    var caption: String?

    var body: some View {
        let fg = Color(readerHex: theme.foregroundHex)
        VStack(alignment: .leading, spacing: DS.Space.md) {
            if !site.isEmpty {
                Text(site)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(readerHex: theme.metaHex))
                    .lineLimit(1)
            }
            Text(title)
                .font(.system(.title, design: .serif).weight(.bold))
                .foregroundStyle(fg)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                ForEach(0..<7, id: \.self) { index in
                    Capsule()
                        .fill(fg.opacity(0.08))
                        .frame(height: 12)
                        .frame(maxWidth: index % 4 == 3 ? 220 : .infinity, alignment: .leading)
                }
            }
            .padding(.top, DS.Space.md)
            if let caption {
                HStack(spacing: DS.Space.sm) {
                    ProgressView()
                    Text(caption)
                        .font(.subheadline)
                        .foregroundStyle(Color(readerHex: theme.mutedHex))
                }
                .padding(.top, DS.Space.lg)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.gutter)
        .padding(.top, DS.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(readerHex: theme.backgroundHex))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
