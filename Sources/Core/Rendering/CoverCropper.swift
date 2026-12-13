import AppKit

enum CoverCropError: LocalizedError {
    case invalidTransform, imageTooLarge
    var errorDescription: String? {
        switch self {
        case .invalidTransform: return L10n.text("The cover crop has invalid dimensions. Reset the crop and try again.")
        case .imageTooLarge: return L10n.text("The selected crop is too large. Increase the zoom or choose a smaller cover.")
        }
    }
}

enum CoverCropper {
    /// Preview offsets are top-left/down-positive; AppKit drawing is up-positive.
    static func rect(imageSize: NSSize, frameSize: CGFloat = 400, scale: CGFloat, offset: CGSize) throws -> CGRect {
        guard imageSize.width.isFinite, imageSize.height.isFinite, imageSize.width > 0, imageSize.height > 0,
              frameSize.isFinite, frameSize > 0, scale.isFinite, scale > 0,
              offset.width.isFinite, offset.height.isFinite else { throw CoverCropError.invalidTransform }
        let totalScale = max(frameSize / imageSize.width, frameSize / imageSize.height) * scale
        let side = frameSize / totalScale
        guard side.isFinite, side > 0 else { throw CoverCropError.invalidTransform }
        return CGRect(x: (imageSize.width - side) / 2 - offset.width / totalScale,
                      y: (imageSize.height - side) / 2 + offset.height / totalScale, width: side, height: side)
    }

    static func crop(_ image: NSImage, frameSize: CGFloat = 400, scale: CGFloat, offset: CGSize) throws -> NSImage {
        let rect = try rect(imageSize: image.size, frameSize: frameSize, scale: scale, offset: offset)
        var proposed = CGRect(origin: .zero, size: image.size)
        guard let source = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else { throw CoverCropError.invalidTransform }
        let pixels = ceil(rect.width * CGFloat(source.width) / image.size.width)
        guard pixels.isFinite, pixels > 0, pixels <= 16_384 else { throw CoverCropError.imageTooLarge }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels), pixelsHigh: Int(pixels),
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CoverCropError.invalidTransform }
        bitmap.size = rect.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        // Bitmap contexts draw in pixels, even when the representation's size
        // is expressed in points (for example, a 300 DPI scanned cover).
        context.cgContext.scaleBy(x: CGFloat(bitmap.pixelsWide) / rect.width,
                                  y: CGFloat(bitmap.pixelsHigh) / rect.height)
        image.draw(in: CGRect(origin: .zero, size: rect.size), from: rect, operation: .copy, fraction: 1)
        let result = NSImage(size: rect.size); result.addRepresentation(bitmap)
        return result
    }
}
