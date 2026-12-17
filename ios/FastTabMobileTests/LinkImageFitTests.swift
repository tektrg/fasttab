import XCTest
@testable import FastTabMobile

/// The rule that keeps every link picture filling its frame: trim baked-in bars, and send
/// pictures that can't fill (tiny, odd-ratio, transparent) to the designed fallback tile.
final class LinkImageFitTests: XCTestCase {
    private typealias Px = LinkImageFit.Pixel
    private let black = Px(luma: 0, alpha: 255)
    private let photo = { (x: Int, y: Int) in Px(luma: UInt8((x * 7 + y * 13) % 200 + 30), alpha: 255) }

    private func grid(_ w: Int, _ h: Int, _ f: @escaping (Int, Int) -> Px) -> LinkImageFit.Sample {
        LinkImageFit.Sample(width: w, height: h, pixel: f)
    }

    func testPlainPhotoFillsUncropped() {
        let s = grid(64, 36, photo)
        XCTAssertEqual(LinkImageFit.decide(pixelSize: CGSize(width: 1280, height: 720), sample: s), .fill(crop: nil))
    }

    func testLetterboxBarsAreCroppedAway() {
        // 64x48 with black bars on the top and bottom 6 rows (a 4:3 thumbnail of a 16:9 video).
        let s = grid(64, 48) { x, y in (y < 6 || y >= 42) ? self.black : self.photo(x, y) }
        guard case .fill(let crop?) = LinkImageFit.decide(pixelSize: CGSize(width: 640, height: 480), sample: s)
        else { return XCTFail("expected a crop") }
        XCTAssertEqual(crop.minY, 60, accuracy: 1)
        XCTAssertEqual(crop.height, 360, accuracy: 1)
        XCTAssertEqual(crop.width, 640, accuracy: 1)
    }

    func testPillarboxBarsAreCroppedAway() {
        let s = grid(64, 36) { x, y in (x < 8 || x >= 56) ? self.black : self.photo(x, y) }
        guard case .fill(let crop?) = LinkImageFit.decide(pixelSize: CGSize(width: 640, height: 360), sample: s)
        else { return XCTFail("expected a crop") }
        XCTAssertEqual(crop.minX, 80, accuracy: 1)
        XCTAssertEqual(crop.width, 480, accuracy: 1)
    }

    func testFaviconSizedImageFallsBack() {
        XCTAssertEqual(LinkImageFit.decide(pixelSize: CGSize(width: 64, height: 64), sample: grid(16, 16, photo)), .fallback)
    }

    func testOddRatioFallsBack() {
        XCTAssertEqual(LinkImageFit.decide(pixelSize: CGSize(width: 1600, height: 200), sample: grid(64, 8, photo)), .fallback)
    }

    func testTransparentLogoFallsBack() {
        let s = grid(32, 32) { x, y in (8..<24).contains(x) && (8..<24).contains(y) ? self.photo(x, y) : Px(luma: 0, alpha: 0) }
        XCTAssertEqual(LinkImageFit.decide(pixelSize: CGSize(width: 512, height: 512), sample: s), .fallback)
    }

    func testMostlyUniformImageIsNotTrimmedToNothing() {
        // A minimal hero: flat colour with a small mark. Never crop more than the cap per side.
        let s = grid(64, 36) { x, y in (30..<34).contains(x) && (16..<20).contains(y) ? self.photo(x, y) : Px(luma: 240, alpha: 255) }
        if case .fill(let crop?) = LinkImageFit.decide(pixelSize: CGSize(width: 1280, height: 720), sample: s) {
            XCTAssertGreaterThanOrEqual(crop.width, 1280 * (1 - 2 * LinkImageFit.maxTrimPerSide) - 1)
        }
    }
}
