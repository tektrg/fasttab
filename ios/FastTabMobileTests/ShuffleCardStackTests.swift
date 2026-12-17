import XCTest
@testable import FastTabMobile

/// The Shuffle card stack's pure rules: what a drag ends as, and where each card of the
/// stack sits (back cards peek above the top one and rise as it is dragged away).
final class ShuffleCardStackTests: XCTestCase {

    // MARK: - Swipe outcome

    func testShortTouchIsATap() {
        XCTAssertEqual(ShuffleSwipe.outcome(translation: CGSize(width: 4, height: -3), predictedEnd: CGSize(width: 6, height: -4)), .tap)
    }

    func testPastThresholdCommits() {
        XCTAssertEqual(ShuffleSwipe.outcome(translation: CGSize(width: 130, height: 0), predictedEnd: CGSize(width: 140, height: 0)), .commit(.moveTo))
        XCTAssertEqual(ShuffleSwipe.outcome(translation: CGSize(width: -130, height: 20), predictedEnd: CGSize(width: -140, height: 20)), .commit(.skip))
    }

    func testShortDragSnapsBack() {
        XCTAssertEqual(ShuffleSwipe.outcome(translation: CGSize(width: 60, height: 0), predictedEnd: CGSize(width: 70, height: 0)), .cancel)
    }

    /// A quick flick that would carry past the threshold counts, as in the reference.
    func testFlickCommitsBeforeThreshold() {
        XCTAssertEqual(ShuffleSwipe.outcome(translation: CGSize(width: -50, height: 0), predictedEnd: CGSize(width: -400, height: 0)), .commit(.skip))
    }

    /// Flicking back toward the middle cancels even if the finger ended past the threshold.
    func testFlickBackCancels() {
        XCTAssertEqual(ShuffleSwipe.outcome(translation: CGSize(width: 130, height: 0), predictedEnd: CGSize(width: 20, height: 0)), .cancel)
    }

    /// A mostly vertical drag is not a decision.
    func testVerticalDragCancels() {
        XCTAssertEqual(ShuffleSwipe.outcome(translation: CGSize(width: 40, height: 300), predictedEnd: CGSize(width: 60, height: 500)), .cancel)
    }

    func testProgressIsClampedZeroToOne() {
        XCTAssertEqual(ShuffleSwipe.progress(dragWidth: 0), 0)
        XCTAssertEqual(ShuffleSwipe.progress(dragWidth: -ShuffleSwipe.threshold / 2), 0.5, accuracy: 0.001)
        XCTAssertEqual(ShuffleSwipe.progress(dragWidth: 999), 1)
    }

    // MARK: - Stack poses

    func testTopCardIsFullSizeAtRest() {
        let pose = ShuffleStackLayout.pose(depth: 0, dragProgress: 0)
        XCTAssertEqual(pose.scale, 1)
        XCTAssertEqual(pose.yOffset, 0)
        XCTAssertEqual(pose.dim, 0)
    }

    /// Back cards sit above the top card (negative y), smaller and dimmer the deeper they are.
    func testBackCardsPeekAboveAndShrink() {
        let one = ShuffleStackLayout.pose(depth: 1, dragProgress: 0)
        let two = ShuffleStackLayout.pose(depth: 2, dragProgress: 0)
        XCTAssertLessThan(one.yOffset, 0)
        XCTAssertLessThan(two.yOffset, one.yOffset)
        XCTAssertLessThan(one.scale, 1)
        XCTAssertLessThan(two.scale, one.scale)
        XCTAssertGreaterThan(two.dim, one.dim)
    }

    /// As the top card leaves, the next one rises into its place, so the hand-off has no jump.
    func testNextCardRisesWithDrag() {
        let rising = ShuffleStackLayout.pose(depth: 1, dragProgress: 1)
        XCTAssertEqual(rising, ShuffleStackLayout.pose(depth: 0, dragProgress: 0))
        let half = ShuffleStackLayout.pose(depth: 1, dragProgress: 0.5)
        XCTAssertGreaterThan(half.scale, ShuffleStackLayout.pose(depth: 1, dragProgress: 0).scale)
    }

    /// The dragged top card itself keeps its pose; the drag offset moves it.
    func testTopCardPoseIgnoresDrag() {
        XCTAssertEqual(ShuffleStackLayout.pose(depth: 0, dragProgress: 0.7), ShuffleStackLayout.pose(depth: 0, dragProgress: 0))
    }

    // MARK: - Fly-off and Reduce Motion

    func testTiltFollowsDragUnlessReduceMotion() {
        XCTAssertGreaterThan(ShuffleSwipe.tiltDegrees(dragWidth: 100, reduceMotion: false), 0)
        XCTAssertLessThan(ShuffleSwipe.tiltDegrees(dragWidth: -100, reduceMotion: false), 0)
        XCTAssertEqual(ShuffleSwipe.tiltDegrees(dragWidth: 100, reduceMotion: true), 0)
    }

    func testExitFliesOffOrFadesInPlace() {
        let fly = ShuffleSwipe.exit(.skip, from: CGSize(width: -130, height: 10), reduceMotion: false)
        XCTAssertLessThan(fly.offset.width, -400)
        XCTAssertEqual(fly.opacity, 1)
        let fade = ShuffleSwipe.exit(.moveTo, from: CGSize(width: 130, height: 10), reduceMotion: true)
        XCTAssertEqual(fade.offset, .zero, "Reduce Motion: no travel, the card just fades")
        XCTAssertEqual(fade.opacity, 0)
    }

    // MARK: - Messy stack

    /// Cards behind the top one sit a little askew, the same way every redraw (seeded by item id).
    func testMessIsStablePerItemAndZeroOnTop() {
        let a = ShuffleStackLayout.pose(depth: 1, dragProgress: 0, seed: "item-a")
        XCTAssertEqual(a, ShuffleStackLayout.pose(depth: 1, dragProgress: 0, seed: "item-a"))
        XCTAssertNotEqual(a.rotation, 0)
        let top = ShuffleStackLayout.pose(depth: 0, dragProgress: 0, seed: "item-a")
        XCTAssertEqual(top.rotation, 0)
        XCTAssertEqual(top.xOffset, 0)
    }

    func testMessDiffersBetweenItemsAndStaysSmall() {
        let ids = (0..<40).map { "id-\($0)" }
        let poses = ids.map { ShuffleStackLayout.pose(depth: 2, dragProgress: 0, seed: $0) }
        XCTAssertGreaterThan(Set(poses.map(\.rotation)).count, 10, "items look different")
        for pose in poses {
            XCTAssertLessThanOrEqual(abs(pose.rotation), ShuffleStackLayout.maxRotation)
            XCTAssertGreaterThanOrEqual(abs(pose.rotation), ShuffleStackLayout.minRotation)
            XCTAssertLessThanOrEqual(abs(pose.xOffset), ShuffleStackLayout.maxXOffset)
        }
    }

    /// The next card straightens as the top card is dragged away, ending square on top.
    func testMessFadesOutAsCardRises() {
        let risen = ShuffleStackLayout.pose(depth: 1, dragProgress: 1, seed: "x")
        XCTAssertEqual(risen, ShuffleStackLayout.pose(depth: 0, dragProgress: 0, seed: "x"))
        let half = ShuffleStackLayout.pose(depth: 1, dragProgress: 0.5, seed: "x")
        XCTAssertLessThan(abs(half.rotation), abs(ShuffleStackLayout.pose(depth: 1, dragProgress: 0, seed: "x").rotation))
    }

    func testReduceMotionDropsRotationKeepsOffset() {
        let pose = ShuffleStackLayout.pose(depth: 1, dragProgress: 0, seed: "item-a", reduceMotion: true)
        XCTAssertEqual(pose.rotation, 0)
    }

    // MARK: - Depth blur

    func testBackCardsBlurMoreWithDepthTopIsSharp() {
        XCTAssertEqual(ShuffleStackLayout.blurRadius(depth: 0, reduceTransparency: false), 0)
        let one = ShuffleStackLayout.blurRadius(depth: 1, reduceTransparency: false)
        let two = ShuffleStackLayout.blurRadius(depth: 2, reduceTransparency: false)
        XCTAssertGreaterThan(one, 0)
        XCTAssertGreaterThan(two, one)
        XCTAssertLessThanOrEqual(two, 4, "soft, not smeared")
    }

    func testNoBlurWithReduceTransparency() {
        XCTAssertEqual(ShuffleStackLayout.blurRadius(depth: 2, reduceTransparency: true), 0)
    }
}
