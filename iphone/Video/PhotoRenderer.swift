import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Pictures passed between background work and the window. CGImage never changes once made.
struct Picture: @unchecked Sendable { let image: CGImage }
struct Frame: @unchecked Sendable { let buffer: CVPixelBuffer }

/// Draws photos onto a 4K canvas from their original files.
enum PhotoRenderer {
    static let width = 3840, height = 2160
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let layout = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Reads a photo upright and fully decoded, with no more pixels than a 4K TV can show.
    static func load(_ source: CGImageSource) -> Picture? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: width]
        guard let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let scale = min(1, Double(width) / Double(photo.width), Double(height) / Double(photo.height))
        if scale == 1 { return Picture(image: photo) }
        return copy(photo, Int((Double(photo.width) * scale).rounded()), Int((Double(photo.height) * scale).rounded()))
    }

    /// Every pixel of the photo, for zooming in, unless it is enormous.
    static func loadWhole(_ source: CGImageSource) -> Picture? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 10_000]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).flatMap { copy($0, $0.width, $0.height) }
    }

    /// Where to draw a photo so that `part` of it, in shares from its top left, fills as much of the TV as it can.
    static func place(_ w: Double, _ h: Double, part: CGRect?) -> CGRect {
        let W = Double(width), H = Double(height), fit = min(W / w, H / h)
        let part = part ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let scale = max(fit, min(W / (part.width * w), H / (part.height * h)))
        func start(_ size: Double, _ middle: Double, _ room: Double) -> Double {
            size <= room ? (room - size) / 2 : min(0, max(room - size, room / 2 - middle * size)) // no black edge next to a photo that reaches further
        }
        let dw = (w * scale).rounded(), dh = (h * scale).rounded()
        return CGRect(x: start(dw, part.midX, W).rounded(), y: start(dh, part.midY, H).rounded(), width: dw, height: dh)
    }

    private static func copy(_ image: CGImage, _ w: Int, _ h: Int) -> Picture? {
        guard let canvas = CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: layout) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        return canvas.makeImage().map(Picture.init)
    }

    private static func draw(_ photo: Picture?, _ part: CGRect?, on canvas: CGContext, _ quality: CGInterpolationQuality) {
        canvas.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.interpolationQuality = quality
        guard let image = photo?.image else { return }
        let at = place(Double(image.width), Double(image.height), part: part)
        canvas.draw(image, in: CGRect(x: at.minX, y: Double(height) - at.maxY, width: at.width, height: at.height)) // counted from the bottom
    }

    /// The picture for the TV as a JPEG file: in 1080p, which is what most TVs draw pages in, `large` in 4K,
    /// or `small` for photos that fly past. `quickly` is for while zooming.
    static func still(_ photo: Picture?, part: CGRect? = nil, large: Bool = false, small: Bool = false, quickly: Bool = false) -> Data? {
        let share = large ? 1 : small ? 4 : 2, quickly = quickly || small
        guard let canvas = CGContext(data: nil, width: width / share, height: height / share, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: layout) else { return nil }
        canvas.scaleBy(x: 1 / Double(share), y: 1 / Double(share))
        draw(photo, part, on: canvas, quickly ? .medium : .high)
        let file = NSMutableData()
        guard let image = canvas.makeImage(), let writer = CGImageDestinationCreateWithData(file, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: quickly ? 0.85 : 0.95] as [CFString: Any] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? file as Data : nil
    }

    /// The picture for the TV: the photo, or the part zoomed in on, on black. Without a photo, only black.
    static func compose(_ photo: Picture?, part: CGRect? = nil, quickly: Bool = false) -> Frame? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        guard let buffer = made else { return nil }
        for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB),
                             (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let canvas = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: sRGB, bitmapInfo: layout) else { return nil }
        draw(photo, part, on: canvas, quickly ? .low : .high)
        canvas.flush()
        return Frame(buffer: buffer)
    }
}
