import SwiftUI
import WidgetKit

enum WidgetPalette {
    /// Emphasis text (words read, counts). 1.0.0: orange; shared look: the app accent.
    static let accent = IndieLook.pick(SharedInk.accent, legacy: Color.orange) // indie-design: allow (1.0.0 value)
    /// Same "today" ring as the reader.
    static let ring = SharedInk.ringToday
    /// Fixed widget type sizes (widget layouts are fixed; the system scales widgets as a whole).
    static let bigNumber: CGFloat = 40
    static let weekdayLabel: CGFloat = 9
}

/// Rounded tile with the site's first letter, the widget's stand-in for a favicon
/// (widgets cannot fetch icons, and the snapshot stays text-only apart from Shuffle's image).
struct SiteMonogram: View {
    let domain: String
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Self.color(for: domain).gradient)
            .frame(width: size, height: size)
            .overlay(
                Text(domain.first.map { String($0).uppercased() } ?? "•")
                    .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                    .foregroundStyle(SharedInk.onMonogram)
            )
    }

    /// Stable per domain, so a site keeps its color across reloads.
    private static func color(for domain: String) -> Color {
        let palette = SharedInk.monogramPalette
        let hash = domain.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[hash % palette.count]
    }
}

/// Title + domain row, tappable in medium/large widgets.
struct WidgetLinkRow: View {
    let link: WidgetSnapshot.Link

    var body: some View {
        Link(destination: WidgetDeepLink.read(url: link.url, title: link.title, highlightID: nil).url) {
            HStack(spacing: 8) {
                SiteMonogram(domain: link.domain)
                VStack(alignment: .leading, spacing: 1) {
                    Text(link.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(link.domain).font(.caption2).foregroundStyle(SharedInk.secondaryStyle).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct WidgetHeader: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(WidgetPalette.accent)
            .lineLimit(1)
    }
}

/// Shown when the app has not written anything for this widget yet.
struct WidgetEmptyMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(SharedInk.secondaryStyle)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
