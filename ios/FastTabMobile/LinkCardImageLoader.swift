import Foundation
import ImageIO
import UIKit

/// Downloads a link-card image and decodes it downsampled, so a feed of cards never holds
/// full-resolution photos in memory. Not main-actor bound: decoding runs off the main thread.
enum LinkCardImageLoader {
    /// Large enough for the full-width Tab Switcher / Random cards, small for the feed thumbnail.
    static let cardMaxPixelSize: CGFloat = 900
    static let avatarMaxPixelSize: CGFloat = 96

    /// YouTube `hqdefault` is 4:3 with black bars: a video fills the middle 16:9 band,
    /// a Short the middle 9:16 column.
    enum Crop: Sendable {
        case none, widescreen, portrait

        var aspectRatio: CGFloat? {
            switch self {
            case .none: nil
            case .widescreen: 16.0 / 9.0
            case .portrait: 9.0 / 16.0
            }
        }
    }

    /// `fit`: apply `LinkImageFit` (trim baked-in bars; nil for pictures that can't fill, so the
    /// card shows its designed fallback). Off for avatars and GitHub's whole-image card.
    static func image(from url: URL?, maxPixelSize: CGFloat, crop: Crop = .none, fit: Bool = true) async -> UIImage? {
        guard let url else { return nil }
        let request = URLRequest(url: cardSizedURL(url), timeoutInterval: 8)
        guard let (body, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status)
        else { return nil }
        return decode(body, maxPixelSize: maxPixelSize, crop: crop, fit: fit)
    }

    /// X media URLs from the API ask for `name=orig` (full camera resolution); `medium`
    /// (≤1200 px) is plenty for a card. Other URLs are returned unchanged.
    static func cardSizedURL(_ url: URL) -> URL {
        guard url.host()?.lowercased() == "pbs.twimg.com",
              url.path.hasPrefix("/media/") || url.path.contains("video_thumb"),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        var queryItems = (components.queryItems ?? []).filter { $0.name != "name" }
        queryItems.append(URLQueryItem(name: "name", value: "medium"))
        components.queryItems = queryItems
        return components.url ?? url
    }

    /// The centered rect of `size` with the given width / height ratio.
    static func centerCropRect(for size: CGSize, aspectRatio: CGFloat) -> CGRect {
        let imageRatio = size.width / size.height
        if imageRatio > aspectRatio {
            let width = (size.height * aspectRatio).rounded()
            return CGRect(x: ((size.width - width) / 2).rounded(), y: 0, width: width, height: size.height)
        }
        let height = (size.width / aspectRatio).rounded()
        return CGRect(x: 0, y: ((size.height - height) / 2).rounded(), width: size.width, height: height)
    }

    private static func decode(_ body: Data, maxPixelSize: CGFloat, crop: Crop, fit: Bool) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let source = CGImageSourceCreateWithData(body as CFData, nil),
              var cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        if let aspectRatio = crop.aspectRatio {
            let fullSize = CGSize(width: cgImage.width, height: cgImage.height)
            cgImage = cgImage.cropping(to: centerCropRect(for: fullSize, aspectRatio: aspectRatio)) ?? cgImage
        }
        if fit {
            guard let fitted = fitted(cgImage) else { return nil }
            cgImage = fitted
        }
        return UIImage(cgImage: cgImage)
    }

    /// For pictures that arrive already decoded (LinkPresentation): downsample, then fit.
    static func fittedCardImage(_ image: UIImage) -> UIImage? {
        let longSide = max(image.size.width, image.size.height) * image.scale
        let target = longSide > cardMaxPixelSize ? cardMaxPixelSize / longSide : 1
        // Both calls decode now (we are off the main thread), so a view never decodes on draw.
        let small = target < 1
            ? image.preparingThumbnail(of: CGSize(width: image.size.width * image.scale * target,
                                                  height: image.size.height * image.scale * target))
            : image.preparingForDisplay()
        guard let cg = (small ?? image).cgImage, let out = fitted(cg) else { return nil }
        return UIImage(cgImage: out)
    }

    /// Applies `LinkImageFit` using a ≤64 px sample. Nil = show the fallback tile.
    static func fitted(_ image: CGImage) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        guard let sample = sample(image) else { return image }
        switch LinkImageFit.decide(pixelSize: size, sample: sample) {
        case .fallback: return nil
        case .fill(nil): return image
        case .fill(let rect?): return image.cropping(to: rect) ?? image
        }
    }

    private static func sample(_ image: CGImage) -> LinkImageFit.Sample? {
        let scale = 64 / CGFloat(max(image.width, image.height, 1))
        let w = max(1, Int((CGFloat(image.width) * min(scale, 1)).rounded()))
        let h = max(1, Int((CGFloat(image.height) * min(scale, 1)).rounded()))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        let pixels = bytes
        // CGContext rows run bottom-up; flip so y = 0 is the image's top.
        return LinkImageFit.Sample(width: w, height: h) { x, y in
            let i = ((h - 1 - y) * w + x) * 4
            let luma = (Int(pixels[i]) * 299 + Int(pixels[i + 1]) * 587 + Int(pixels[i + 2]) * 114) / 1000
            return LinkImageFit.Pixel(luma: UInt8(luma), alpha: pixels[i + 3])
        }
    }
}
