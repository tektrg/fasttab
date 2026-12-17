import CoreGraphics

/// What one drag on the top Shuffle card ends as. Pure, so the rules are tested headless.
enum ShuffleSwipeOutcome: Equatable {
    /// Barely moved: open the card.
    case tap
    /// Not far or fast enough (or mostly vertical): snap back.
    case cancel
    /// Swiped off: skip (left) or move/save/open (right).
    case commit(RandomCardDecision)
}

enum ShuffleSwipe {
    /// Horizontal travel that commits a swipe.
    static let threshold: CGFloat = 120
    /// Below this travel a drag is a tap.
    static let tapSlop: CGFloat = 10
    /// How far a committed card travels off screen.
    static let exitDistance: CGFloat = 600

    /// `predictedEnd` is the gesture's predicted end translation, so a quick flick commits early
    /// and a flick back toward the middle cancels.
    static func outcome(translation: CGSize, predictedEnd: CGSize) -> ShuffleSwipeOutcome {
        if hypot(translation.width, translation.height) < tapSlop { return .tap }
        guard abs(translation.width) >= abs(translation.height) * 0.6 else { return .cancel }
        let landing = predictedEnd.width
        if landing > threshold, translation.width > 0 { return .commit(.moveTo) }
        if landing < -threshold, translation.width < 0 { return .commit(.skip) }
        return .cancel
    }

    /// 0 at rest, 1 once the drag reaches the commit threshold either way.
    static func progress(dragWidth: CGFloat) -> Double {
        Double(min(1, abs(dragWidth) / threshold))
    }

    /// The top card leans with the drag; none under Reduce Motion.
    static func tiltDegrees(dragWidth: CGFloat, reduceMotion: Bool) -> Double {
        reduceMotion ? 0 : Double(dragWidth / 20)
    }

    struct Exit: Equatable {
        let offset: CGSize
        let opacity: Double
    }

    /// Where a committed card ends: off the side it was swiped to, or (Reduce Motion) faded in place.
    static func exit(_ decision: RandomCardDecision, from translation: CGSize, reduceMotion: Bool) -> Exit {
        if reduceMotion { return Exit(offset: .zero, opacity: 0) }
        let direction: CGFloat = decision == .skip ? -1 : 1
        return Exit(offset: CGSize(width: direction * exitDistance, height: translation.height), opacity: 1)
    }
}

/// Where each card of the Shuffle stack sits. The cards behind the top one peek out above it,
/// a little smaller, dimmer and slightly askew (a messy pile), and rise and straighten one step
/// as the top card is dragged away.
enum ShuffleStackLayout {
    struct Pose: Equatable {
        var scale: CGFloat
        var yOffset: CGFloat
        /// 0 = full colour, toward 1 = faded into the canvas.
        var dim: Double
        /// Messy-pile lean in degrees; 0 on the top card.
        var rotation: Double = 0
        /// Messy-pile sideways nudge in points; 0 on the top card.
        var xOffset: CGFloat = 0
    }

    static let scaleStep: CGFloat = 0.06
    static let peekStep: CGFloat = 22
    static let dimStep: Double = 0.18
    static let minRotation: Double = 1.5
    static let maxRotation: Double = 4
    static let maxXOffset: CGFloat = 10

    /// `depth` 0 is the top card; `dragProgress` is `ShuffleSwipe.progress` of the top card's drag.
    /// `seed` (the item id) fixes the card's lean, so it never jitters on redraw. Reduce Motion: no lean.
    static func pose(depth: Int, dragProgress: Double, seed: String? = nil, reduceMotion: Bool = false) -> Pose {
        let mess = seed.map { Self.mess(seed: $0, reduceMotion: reduceMotion) } ?? (0, 0)
        let here = Self.rest(depth, mess: mess)
        guard depth > 0 else { return here }
        let target = Self.rest(depth - 1, mess: mess)
        let t = CGFloat(min(max(dragProgress, 0), 1))
        if t >= 1 { return target }
        return Pose(
            scale: here.scale + (target.scale - here.scale) * t,
            yOffset: here.yOffset + (target.yOffset - here.yOffset) * t,
            dim: here.dim + (target.dim - here.dim) * Double(t),
            rotation: here.rotation + (target.rotation - here.rotation) * Double(t),
            xOffset: here.xOffset + (target.xOffset - here.xOffset) * t
        )
    }

    private static func rest(_ depth: Int, mess: (rotation: Double, x: CGFloat)) -> Pose {
        let d = CGFloat(max(depth, 0))
        let askew = depth > 0
        return Pose(scale: 1 - d * scaleStep, yOffset: -d * peekStep, dim: Double(d) * dimStep,
                    rotation: askew ? mess.rotation : 0, xOffset: askew ? mess.x : 0)
    }

    /// Soft depth-of-field on the cards behind: 2 pt at depth 1, 3 pt at depth 2; the top card is
    /// sharp. A fixed radius per depth (not tied to the drag), so the blur filter only changes when
    /// a card moves up. None with Reduce Transparency.
    static func blurRadius(depth: Int, reduceTransparency: Bool) -> CGFloat {
        guard depth > 0, !reduceTransparency else { return 0 }
        return 1 + CGFloat(depth)
    }

    /// Lean and nudge from a stable hash of the id (FNV-1a; `hashValue` changes every launch).
    private static func mess(seed: String, reduceMotion: Bool) -> (rotation: Double, x: CGFloat) {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let u1 = Double(hash & 0xFFFF) / Double(0xFFFF)
        let u2 = Double((hash >> 16) & 0xFFFF) / Double(0xFFFF)
        let sign: Double = (hash >> 32) & 1 == 0 ? 1 : -1
        let rotation = reduceMotion ? 0 : sign * (minRotation + (maxRotation - minRotation) * u1)
        return (rotation, CGFloat(u2 * 2 - 1) * maxXOffset)
    }
}
