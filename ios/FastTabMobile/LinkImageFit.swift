import CoreGraphics
import Foundation

/// Why a link picture can fail to fill its frame even with aspect-fill: the gap is in the pixels.
/// Bars baked into the image (letterbox / pillarbox), transparent logos, favicon-sized or very
/// thin images. Pure, so the rule is tested headless; `LinkCardImageLoader` applies it off the
/// main thread on a small sample of the decoded image.
enum LinkImageFit {
    struct Pixel: Equatable {
        var luma: UInt8
        var alpha: UInt8
    }

    /// A small downscaled copy of the image (e.g. 64 px on the long side).
    struct Sample {
        let width: Int
        let height: Int
        let pixel: (Int, Int) -> Pixel
    }

    enum Decision: Equatable {
        /// Show it aspect-filled; `crop` (in image pixels) removes baked-in bars.
        case fill(crop: CGRect?)
        /// Can't fill nicely: show the designed fallback tile instead.
        case fallback
    }

    /// Smaller than this on the short side (after trimming) = an icon, not a picture.
    static let minSide: CGFloat = 120
    /// Wider/taller than this ratio = a banner or strip that crops to nothing useful.
    static let maxRatio: CGFloat = 3
    /// More than this share of see-through pixels = a logo on transparency.
    static let maxTransparentShare = 0.15
    /// A bar is never more than this share of one side; keeps flat-colour heroes intact.
    static let maxTrimPerSide: CGFloat = 0.3
    private static let lumaTolerance = 10

    static func decide(pixelSize: CGSize, sample: Sample) -> Decision {
        guard pixelSize.width > 0, pixelSize.height > 0, sample.width > 0, sample.height > 0 else { return .fallback }
        if transparentShare(sample) > maxTransparentShare { return .fallback }
        let trim = trimmedRect(sample)
        let sx = pixelSize.width / CGFloat(sample.width), sy = pixelSize.height / CGFloat(sample.height)
        let crop = CGRect(x: trim.minX * sx, y: trim.minY * sy, width: trim.width * sx, height: trim.height * sy).integral
            .intersection(CGRect(origin: .zero, size: pixelSize))
        let short = min(crop.width, crop.height), long = max(crop.width, crop.height)
        if short < minSide || long / short > maxRatio { return .fallback }
        return .fill(crop: crop.size == pixelSize ? nil : crop)
    }

    private static func transparentShare(_ s: Sample) -> Double {
        var clear = 0
        for y in 0..<s.height { for x in 0..<s.width where s.pixel(x, y).alpha < 128 { clear += 1 } }
        return Double(clear) / Double(s.width * s.height)
    }

    /// Strips uniform rows/columns from each edge (in sample coordinates).
    private static func trimmedRect(_ s: Sample) -> CGRect {
        func uniform(_ points: [(Int, Int)], like ref: Pixel) -> Bool {
            points.allSatisfy { abs(Int(s.pixel($0.0, $0.1).luma) - Int(ref.luma)) <= lumaTolerance }
        }
        let maxRows = Int(CGFloat(s.height) * maxTrimPerSide), maxCols = Int(CGFloat(s.width) * maxTrimPerSide)
        var top = 0, bottom = 0, left = 0, right = 0
        let tl = s.pixel(0, 0), br = s.pixel(s.width - 1, s.height - 1)
        while top < maxRows, uniform((0..<s.width).map { ($0, top) }, like: tl) { top += 1 }
        while bottom < maxRows, uniform((0..<s.width).map { ($0, s.height - 1 - bottom) }, like: br) { bottom += 1 }
        while left < maxCols, uniform((0..<s.height).map { (left, $0) }, like: tl) { left += 1 }
        while right < maxCols, uniform((0..<s.height).map { (s.width - 1 - right, $0) }, like: br) { right += 1 }
        // A side trimmed all the way to the cap is a flat background, not a bar: keep it.
        if top == maxRows { top = 0 }; if bottom == maxRows { bottom = 0 }
        if left == maxCols { left = 0 }; if right == maxCols { right = 0 }
        return CGRect(x: left, y: top, width: s.width - left - right, height: s.height - top - bottom)
    }
}
