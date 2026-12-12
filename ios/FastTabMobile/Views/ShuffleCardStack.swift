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
/// a little smaller and dimmer, and rise one step as the top card is dragged away.
enum ShuffleStackLayout {
    struct Pose: Equatable {
        var scale: CGFloat
        var yOffset: CGFloat
        /// 0 = full colour, toward 1 = faded into the canvas.
        var dim: Double
    }

    static let scaleStep: CGFloat = 0.06
    static let peekStep: CGFloat = 22
    static let dimStep: Double = 0.18

    /// `depth` 0 is the top card; `dragProgress` is `ShuffleSwipe.progress` of the top card's drag.
    static func pose(depth: Int, dragProgress: Double) -> Pose {
        let here = Self.rest(depth)
        guard depth > 0 else { return here }
        let target = Self.rest(depth - 1)
        let t = CGFloat(min(max(dragProgress, 0), 1))
        if t >= 1 { return target }
        return Pose(
            scale: here.scale + (target.scale - here.scale) * t,
            yOffset: here.yOffset + (target.yOffset - here.yOffset) * t,
            dim: here.dim + (target.dim - here.dim) * Double(t)
        )
    }

    private static func rest(_ depth: Int) -> Pose {
        let d = CGFloat(max(depth, 0))
        return Pose(scale: 1 - d * scaleStep, yOffset: -d * peekStep, dim: Double(d) * dimStep)
    }
}
