import AppKit
import ImageIO

/// Cross the reader-to-main boundary with only the bounded image and its
/// analysis. Keep the original color space and alpha for display.
struct PreparedArtwork: Sendable {
    private let image: CGImage
    private let palette: ArtworkPalette.Samples

    nonisolated static func prepare(_ data: Data) -> PreparedArtwork? {
        guard let image = ArtworkImage.decode(data, maxPixel: ArtworkImage.maxPixel) else {
            return nil
        }
        return Self(image: image, palette: ArtworkPalette.samples(image))
    }

    @MainActor
    func materialize() -> (image: NSImage, identity: String, colors: [NSColor]) {
        (ArtworkImage.wrap(image), palette.identity, palette.colors)
    }
}

/// Bounded artwork preparation for the 56pt cover.
///
/// The real display input is 56pt; at the current 2x backing scale that is
/// 112px. 256px leaves margin for 3x/non-square sources without retaining the
/// original full-size decoded image. Larger sources are downsampled from the
/// compressed bytes with ImageIO, never by decoding the full image first.
enum ArtworkImage {
    static let maxPixel = 256

    static func prepare(_ data: Data, maxPixel: Int = ArtworkImage.maxPixel) -> NSImage? {
        decode(data, maxPixel: maxPixel).map(wrap)
    }

    fileprivate static func wrap(_ cg: CGImage) -> NSImage {
        NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    fileprivate static func decode(_ data: Data, maxPixel: Int) -> CGImage? {
        guard !data.isEmpty, maxPixel > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let limit = max(1, maxPixel)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation == 1, width > 0, height > 0, max(width, height) <= limit {
            // A direct ImageIO image can retain the entire encoded payload
            // even after its pixels were sampled. Preserve its native pixel
            // values, color space and alpha without drawing or resampling it.
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return detachedBitmap(image) ?? image
        } else {
            // Any non-1 EXIF orientation must go through ImageIO's transform
            // path, including small images. The budget is capped by the source
            // longest side so small images are never enlarged.
            let thumbnailLimit = width > 0 && height > 0
                ? min(limit, max(width, height)) : limit
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: thumbnailLimit
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }

    private static func detachedBitmap(_ image: CGImage) -> CGImage? {
        // Keep uncommon formats (including HDR) on the original ImageIO path.
        guard image.width <= maxPixel, image.height <= maxPixel, !image.isMask,
              image.bitsPerComponent == 8, image.bitsPerPixel <= 32,
              image.bytesPerRow <= maxPixel * 4, let space = image.colorSpace,
              space.model == .rgb || space.model == .monochrome,
              let bytes = image.dataProvider?.data,
              CFDataGetLength(bytes) == image.bytesPerRow * image.height,
              let provider = CGDataProvider(data: bytes) else { return nil }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent,
                       bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: space,
                       bitmapInfo: image.bitmapInfo, provider: provider, decode: image.decode,
                       shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent)
    }
}
