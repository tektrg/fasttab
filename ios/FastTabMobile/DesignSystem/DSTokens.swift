import IndieDesignTokens
import SwiftUI
import UIKit

// FastTab mobile design tokens. Every color, spacing, radius, font and shadow a screen
// uses comes from here, so the app reads as one product. See `README.md` beside this
// file for when to use which token. Rule of thumb: if you are typing a number or an
// RGB value in a view, it belongs here instead.
public enum DS {

    // MARK: - Color

    /// Warm "paper" palette: stone-white canvas, white cards in light mode; a warm
    /// near-black canvas with charcoal cards in dark mode.
    public enum Palette {
        /// Behind everything: the page. Use `.dsCanvas()` rather than reading this.
        /// Shared look: one flat `surface.canvas` (top == bottom).
        public static let canvasTop = IndieLook.pick(IndieTokens.Surface.canvas.color, legacy: DSLegacy.canvasTop)
        public static let canvasBottom = IndieLook.pick(IndieTokens.Surface.canvas.color, legacy: DSLegacy.canvasBottom)
        public static let canvas = LinearGradient(
            colors: [canvasTop, canvasBottom], startPoint: .top, endPoint: .bottom
        )

        /// Cards, list rows, sheets resting on the canvas.
        public static let surface = IndieLook.pick(IndieTokens.Surface.raised.color, legacy: DSLegacy.surface)
        /// Unselected chips, thumbnail placeholders, inset fields — a step darker than the canvas.
        public static let surfaceMuted = IndieLook.pick(IndieTokens.Surface.sunken.color, legacy: DSLegacy.surfaceMuted)
        /// 1pt outlines where a line means something (input edge, focus). Regions use tone, not lines.
        public static let hairline = IndieLook.pick(IndieTokens.Border.subtle.color, legacy: DSLegacy.hairline)
        /// Article card fill: the shared warm-neutral canvas (IndieTokens `surface.canvas`).
        /// The hero image fades into this color, so both must be the same token.
        public static let articleCard = IndieTokens.Surface.canvas.color
        /// Article card outline (IndieTokens `border.default`). Shared look: no outline
        /// (owner 2026-12-11, surfaces not borders); see `showsArticleCardOutline`.
        public static let articleCardBorder = IndieTokens.Border.default.color
        public static let showsArticleCardOutline = !IndieLook.isOn
        /// Article card summary text (IndieTokens `text.muted`).
        public static let articleCardSummary = IndieTokens.Text.muted.color

        /// Text hierarchy.
        public static let textPrimary = IndieLook.pick(IndieTokens.Text.primary.color, legacy: DSLegacy.primary)
        public static let textSecondary = IndieLook.pick(IndieTokens.Text.secondary.color, legacy: DSLegacy.secondary)
        public static let textMuted = IndieLook.pick(IndieTokens.Text.muted.color, legacy: DSLegacy.secondary)

        /// Floating toast pill, and the text on it.
        public static let toastBackground = IndieLook.pick(IndieTokens.Surface.inverse.color, legacy: DSLegacy.toastBackground)
        public static let toastText = IndieLook.pick(IndieTokens.Text.inverse.color, legacy: DSLegacy.white)
        /// Scrim under text laid over a photo. Dark in both modes on purpose: it sits on images.
        public static let imageScrim = Color.black.opacity(0.55) // indie-design: allow (on photos, both modes)

        /// Text and icons laid over a photo (with `imageScrim` behind), and the dimmer behind a sliding sheet.
        public static let onImage = Color.white // indie-design: allow (on photos, both modes)
        public static let dimmer = Color.black // indie-design: allow (dims content behind a sheet)
        /// Outline of small round controls (color swatches).
        public static let controlEdge = IndieLook.pick(IndieTokens.Border.default.color, legacy: DSLegacy.primary.opacity(0.15))
        /// Ring around the selected swatch / option.
        public static let selectionRing = IndieLook.pick(IndieTokens.Border.strong.color, legacy: DSLegacy.primary)
        /// "Other" slice of a chart: quiet, never a category hue.
        public static let chartOther = IndieLook.pick(IndieTokens.Text.faint.color, legacy: DSLegacy.secondary.opacity(0.45))
        /// Track behind a progress ring or bar.
        public static let progressTrack = IndieLook.pick(IndieTokens.Border.default.color, legacy: DSLegacy.secondary.opacity(0.25))
        public static let progressBarTrack = IndieLook.pick(IndieTokens.Border.subtle.color, legacy: Color.black.opacity(0.15)) // indie-design: allow (1.0.0 value)
        /// Bright edge of a floating glass pill (top-leading → bottom-trailing).
        public static let glassEdge = IndieLook.pick([IndieTokens.Border.glass.color, IndieTokens.Border.glass.color],
                                                     legacy: [DSLegacy.white.opacity(0.45), DSLegacy.white.opacity(0.15)])

        /// Text on a deck card without a photo (text-only posts, highlight quotes). 1.0.0 deck is always dark.
        public static let deckText = IndieLook.pick(IndieTokens.Text.primary.color, legacy: DSLegacy.white)
        /// Stronger scrim behind a duration badge on a thumbnail.
        public static let imageScrimStrong = Color.black.opacity(0.6) // indie-design: allow (on photos, both modes)
        /// Text-only link tiles (X posts, Reddit) when a link has no image.
        public static let textTile = IndieLook.pick(IndieTokens.Surface.sunken.color, legacy: DSLegacy.textTile)
        public static let redditTile = IndieLook.pick(IndieTokens.Tag.orangeBg.color, legacy: DSLegacy.redditTile)
        /// Plate behind a favicon so dark/light icons both show.
        public static let faviconPlateLight = IndieLook.pick(IndieTokens.Surface.sunken.color, legacy: DSLegacy.secondarySystemFill)
        public static let faviconPlateDark = Color.white.opacity(0.9) // indie-design: allow (dark-mode plate for dark favicons)
        /// Soft shadow under the selected sub-tab pill.
        public static let pillShadow = Color.black.opacity(0.12) // indie-design: allow (native shadow)

        /// Tab Switcher deck. 1.0.0: always dark. Shared look: follows light/dark (owner 2026-12-11).
        public static let deckTop = IndieLook.pick(IndieTokens.Surface.canvas.color, legacy: DSLegacy.deckTop)
        public static let deckBottom = IndieLook.pick(IndieTokens.Surface.page.color, legacy: DSLegacy.deckBottom)
        /// Whether the deck is the always-dark immersive mode (1.0.0 look).
        public static let deckIsAlwaysDark = !IndieLook.isOn

        /// Reader page behind the article text. UIKit form for the web view.
        public static let readerPageUIColor = IndieLook.pick(IndieTokens.Surface.raised.uiColor, legacy: DSLegacy.readerPageUIColor)
        public static let readerPage = Color(uiColor: readerPageUIColor)
    }

    /// Text styles for `.foregroundStyle(...)`. 1.0.0: the system hierarchical styles (they follow the
    /// surrounding tint); shared look: the warm text tokens.
    public enum Style {
        public static let primary = IndieLook.pick(AnyShapeStyle(IndieTokens.Text.primary.color), legacy: AnyShapeStyle(HierarchicalShapeStyle.primary))
        public static let secondary = IndieLook.pick(AnyShapeStyle(IndieTokens.Text.secondary.color), legacy: AnyShapeStyle(HierarchicalShapeStyle.secondary))
        /// Edge of an unselected choice option (plan picker): options are content, solid + border.
        public static let optionEdge = IndieLook.pick(AnyShapeStyle(IndieTokens.Border.default.color), legacy: AnyShapeStyle(HierarchicalShapeStyle.quaternary))
        public static let tertiary = IndieLook.pick(AnyShapeStyle(IndieTokens.Text.muted.color), legacy: AnyShapeStyle(HierarchicalShapeStyle.tertiary))
    }

    /// Semantic tints: one meaning per hue, the same everywhere. Pair with `tintFill`
    /// for the soft background behind tinted text. Shared look: one graphite accent for
    /// actions, soft `Tag` pastels for categories, feedback/status colors only for meaning.
    public enum Tint {
        /// The app accent (graphite: dark grey, light grey in dark mode). Root `.tint`.
        public static let accent = IndieAccent.graphite
        /// Default interactive color: primary buttons, links, "tab" things.
        public static let action = SharedInk.accent
        /// Text / icons on an `action` fill.
        public static let onAction = SharedInk.onAccent
        /// AI / Emerging / Intelligence.
        public static let emerging = IndieLook.pick(IndieTokens.Tag.purpleFg.color, legacy: DSLegacy.purple)
        /// Things opened or read on this iPhone.
        public static let recent = IndieLook.pick(IndieTokens.Tag.tealFg.color, legacy: DSLegacy.teal)
        /// Saved bookmarks.
        public static let bookmark = IndieLook.pick(IndieTokens.Tag.orangeFg.color, legacy: DSLegacy.bookmark)
        /// Links sent from the Share Sheet.
        public static let shared = IndieLook.pick(IndieTokens.Tag.blueFg.color, legacy: DSLegacy.blue)
        /// Stale data, pending confirmation, soft warnings.
        public static let warning = IndieLook.pick(IndieTokens.Status.warn.color, legacy: DSLegacy.orange)
        /// Destructive, errors, live/recording.
        public static let destructive = IndieLook.pick(IndieTokens.Tag.redFg.color, legacy: DSLegacy.red)
        /// Done, synced, confirmed.
        public static let success = IndieLook.pick(IndieTokens.Tag.greenFg.color, legacy: DSLegacy.green)
        /// Pinned tab, audible tab.
        public static let pinned = IndieLook.pick(IndieTokens.Tag.orangeFg.color, legacy: DSLegacy.orange)
        public static let audible = IndieLook.pick(IndieTokens.Tag.purpleFg.color, legacy: DSLegacy.purple)
        /// Swipe-action backgrounds draw a white label in both modes, so they use the light-mode ink.
        public static let swipeAdd = IndieLook.pick(IndieTokens.Tag.orangeFg.light.color, legacy: DSLegacy.orange)
        public static let swipeRestore = IndieLook.pick(IndieTokens.Tag.greenFg.light.color, legacy: DSLegacy.green)
        public static let swipeFolder = IndieLook.pick(IndieTokens.Tag.purpleFg.light.color, legacy: DSLegacy.purple)
        /// Brand red of YouTube's "Shorts" badge (third-party brand).
        public static let youtube = Color.red.opacity(0.9) // indie-design: allow
        /// Brand color of Reddit, used on Reddit post tiles (third-party brand).
        public static let reddit = Color(red: 1.0, green: 0.27, blue: 0.0) // indie-design: allow
    }

    /// Reader page theme (web view CSS wants hex strings). Muted = `text.secondary` and links = cobalt 600 in
    /// light mode, so both pass 4.5:1 even on the Sepia preset (`DesignSystemLookTests`). The background presets the person can pick
    /// in Reader settings (Cream, Sepia, Navy ink…) are their own content choice and stay as they are.
    public enum Reader {
        public static let lightBackgroundHex = IndieLook.pick(IndieTokens.Surface.raised.light.hex, legacy: "#FAFAF8")
        public static let darkBackgroundHex = IndieLook.pick(IndieTokens.Surface.raised.dark.hex, legacy: "#141414")
        public struct Ink: Equatable, Sendable { public let foreground, muted, meta, link: String }
        public static let lightInk = IndieLook.pick(
            Ink(foreground: IndieTokens.Text.primary.light.hex, muted: IndieTokens.Text.secondary.light.hex,
                meta: IndieTokens.Text.faint.light.hex, link: IndieTokens.Palette.cobalt600.light.hex),
            legacy: Ink(foreground: "#1A1A1A", muted: "#6B6B6B", meta: "#999999", link: "#0071E3"))
        public static let darkInk = IndieLook.pick(
            Ink(foreground: IndieTokens.Text.primary.dark.hex, muted: IndieTokens.Text.muted.dark.hex,
                meta: IndieTokens.Text.faint.dark.hex, link: IndieTokens.Tag.blueFg.dark.hex),
            legacy: Ink(foreground: "#F0F0EC", muted: "#9A9A9A", meta: "#777777", link: "#4EA8E8"))
    }

    /// Reader highlight marks (behind text, so translucent). Shared look: the soft tag tints + butter.
    public enum Highlight {
        /// (red, green, blue 0–255, alpha) of each mark.
        public static func rgba(_ name: String) -> (Double, Double, Double, Double) {
            guard IndieLook.isOn else { return DSLegacy.highlight(name) }
            let c: IndieRGBA
            switch name {
            case "green": c = IndieTokens.Tag.greenTint.light
            case "blue": c = IndieTokens.Tag.blueTint.light
            case "pink": c = IndieTokens.Tag.pinkTint.light
            default: c = IndieTokens.Palette.butter300.light
            }
            return (Double(c.red), Double(c.green), Double(c.blue), 0.6)
        }
    }

    /// Reading rings (outer = article, inner = today, centre = week): three distinct hues, like
    /// Activity rings, readable on cards in both modes. Shared with the Reading Ring widget.
    public enum Ring {
        public static let article = SharedInk.ringArticle
        public static let today = SharedInk.ringToday
        public static let week = SharedInk.ringWeek
    }

    /// Opacity of a tint when used as a fill behind same-tint text or icons.
    public static let tintFillOpacity: Double = 0.12

    /// Inks for drawn illustrations (onboarding heroes, motion art). Their hues come from the shared
    /// IndieMotion pastel palette; these are the neutral lines around them.
    public enum Art {
        public static let outline = IndieLook.pick(IndieTokens.Text.primary.color.opacity(0.32), legacy: DSLegacy.primary.opacity(0.32))
        public static let textLine = IndieLook.pick(IndieTokens.Text.primary.color.opacity(0.18), legacy: DSLegacy.primary.opacity(0.18))
        public static let faintFill = IndieLook.pick(IndieTokens.Text.primary.color.opacity(0.06), legacy: DSLegacy.primary.opacity(0.06))
        public static let clutter = IndieLook.pick(IndieTokens.Text.primary.color.opacity(0.4), legacy: DSLegacy.primary.opacity(0.4))
        /// Glyph on a saturated pastel tile, and the shimmer sweep.
        public static let onTile = Color.white // indie-design: allow (on drawn tiles, both modes)
        public static let glow = Color.white // indie-design: allow (light sweep, opacity set per mode)
        public static let shadow = Color.black.opacity(0.12) // indie-design: allow (native shadow)
    }

    // MARK: - Layout

    /// 4-pt grid. `gutter` is the page's left/right margin on every screen.
    public enum Space {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = IndieTokens.Space.s1
        public static let sm: CGFloat = IndieTokens.Space.s2
        public static let md: CGFloat = IndieTokens.Space.s3
        public static let lg: CGFloat = IndieTokens.Space.s4
        public static let xl: CGFloat = IndieTokens.Space.s6
        public static let xxl: CGFloat = IndieTokens.Space.s8
        public static let gutter: CGFloat = IndieTokens.Space.s4
        /// Between the sections of a feed-style screen.
        public static let section: CGFloat = IndieTokens.Space.s6
        /// Clears the floating sub-tab bar at the bottom of Tabs / Bookmarks.
        public static let floatingBarClearance: CGFloat = 72
    }

    /// Corner radii, all drawn with `.continuous` curves. Pills and chips use `Capsule`.
    public enum Radius {
        /// Favicons, small inline images.
        public static let xs: CGFloat = IndieTokens.Radius.xs
        /// Thumbnails nested inside a card, small tiles.
        public static let sm: CGFloat = IndieLook.pick(IndieTokens.Radius.md, legacy: 8)
        /// Banners, strips, inline controls.
        public static let md: CGFloat = IndieLook.pick(IndieTokens.Radius.lg, legacy: 12)
        /// Cards.
        public static let lg: CGFloat = IndieLook.pick(IndieTokens.Radius.lg, legacy: 16)
        /// Hero cards: Random deck, Tab Switcher.
        public static let xl: CGFloat = IndieLook.pick(IndieTokens.Radius.xl, legacy: 24)
        /// Color bar beside a quoted highlight.
        public static let mark: CGFloat = 2
        /// Chat-style comment bubble.
        public static let bubble: CGFloat = 18
        /// Article card (Read tab): IndieTokens `radius.xl`.
        public static let articleCard: CGFloat = IndieTokens.Radius.xl
    }

    /// Shuffle deck. Shared look: each card has a header (site, source, action button), a bold title
    /// and an inset picture, with the next cards peeking out above it (reference frames:
    /// `.claude/screens/shuffle-ref`). 1.0.0: full-bleed picture cards stacked below.
    public enum Shuffle {
        public static let headerCards = IndieLook.isOn
        /// Round action button in a card header.
        public static let actionButton: CGFloat = 34
        /// Site icon / avatar in a card header.
        public static let avatar: CGFloat = 32
        /// Card height / width (was 1.7; owner 2026-12-14: a bit shorter).
        public static let cardAspect: CGFloat = 1.45
    }

    // MARK: - Type

    /// Dynamic Type text styles only, so every string scales with the user's text size.
    public enum Font {
        /// Large page headline inside content (not the nav bar).
        public static let display = SwiftUI.Font.title2.weight(.bold)
        /// "Recent Added", "Emerging" …
        public static let sectionTitle = SwiftUI.Font.title3.weight(.bold)
        /// Card title, prominent row title.
        public static let cardTitle = SwiftUI.Font.subheadline.weight(.semibold)
        /// Article card headline: large and bold, like an X article card.
        public static let articleTitle = SwiftUI.Font.headline.weight(.bold)
        /// Article card summary under the headline.
        public static let articleSummary = SwiftUI.Font.subheadline
        public static let body = SwiftUI.Font.body
        /// Secondary line under a title: domain, author, subtitle.
        public static let meta = SwiftUI.Font.caption
        /// Tags, count pills, tiny labels.
        public static let tag = SwiftUI.Font.caption2.weight(.semibold)
        /// Filter chips and tinted capsule buttons.
        public static let control = SwiftUI.Font.footnote.weight(.semibold)
        /// Toast message.
        public static let toast = SwiftUI.Font.subheadline.weight(.medium)
    }

    /// Icon sizes for SF Symbols that are not inline with text.
    public enum IconSize {
        /// Leading icon in a list row or banner.
        public static let row: CGFloat = IndieTokens.IconSize.md
        /// Icon inside an inline (card) empty state.
        public static let inline: CGFloat = 28
        /// Hero icon of a full-screen empty state.
        public static let hero: CGFloat = 44
        /// Feature icon at the top of a paywall.
        public static let paywall: CGFloat = 48
        /// Big symbol on an onboarding step without a drawn hero.
        public static let onboarding: CGFloat = 72
        /// Small leading glyph inside a chip or pill.
        public static let chip: CGFloat = IndieLook.pick(IndieTokens.IconSize.sm, legacy: 13)
        /// Tiny glyph in a dense row (topic counts, badges).
        public static let tiny: CGFloat = IndieLook.pick(IndieTokens.IconSize.xs, legacy: 11)
        /// Small glyph beside a label (sub-tab bar, undo strip).
        public static let small: CGFloat = IndieTokens.IconSize.xs
        /// Leading glyph of a compact row.
        public static let compactRow: CGFloat = IndieTokens.IconSize.sm
        /// Status glyph leading a list row.
        public static let status: CGFloat = IndieTokens.IconSize.lg
        /// Close / clear glyph at the end of a floating bar.
        public static let barControl: CGFloat = 26
    }

    // MARK: - Depth & motion

    public struct Shadow {
        public let color: Color
        public let radius: CGFloat
        public let y: CGFloat
        /// Resting card on the canvas: barely there, mostly for dark-on-light separation.
        public static let card = IndieLook.pick(Shadow(color: .clear, radius: 0, y: 0), legacy: Shadow(color: .black.opacity(0.05), radius: 10, y: 3)) // indie-design: allow (native shadow)
        /// Floating things: toasts, action bars.
        public static let floating = Shadow(color: .black.opacity(0.18), radius: 10, y: 5) // indie-design: allow (native shadow)
    }

    public enum Motion {
        /// Selection changes, chip toggles.
        public static let quick = IndieLook.pick(IndieTokens.Easing.standard.animation(duration: IndieTokens.Duration.base), legacy: Animation.easeInOut(duration: 0.18))
        /// Toast in / out.
        public static let toast = IndieLook.pick(IndieTokens.Easing.out.animation(duration: IndieTokens.Duration.moderate), legacy: Animation.easeInOut(duration: 0.2))
        /// How long a toast stays up.
        public static let toastDuration: Duration = .seconds(2.5)
        /// Toasts that ask the user to act elsewhere ("confirm on your Mac").
        public static let toastLongDuration: Duration = .seconds(3.5)
        /// IndieMotion's settle beat (`MotionStyle.settleEase`, a bouncy spring) as a SwiftUI animation:
        /// a card landing in the Shuffle stack. Reduce Motion: `settleReduced`.
        public static let settle = Animation.bouncy(duration: 0.42, extraBounce: 0.08)
        public static let settleReduced = Animation.easeOut(duration: 0.2)
    }
}

public extension View {
    func dsShadow(_ shadow: DS.Shadow) -> some View {
        self.shadow(color: shadow.color, radius: shadow.radius, y: shadow.y)
    }
}
