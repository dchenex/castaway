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
        return copy(photo, Int((Double(photo.width) * scale).rounded()), Int((Double(photo.height) * scale).rounded()))
    }

    private static func copy(_ image: CGImage, _ w: Int, _ h: Int) -> Picture? {
        guard let canvas = CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: layout) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        return canvas.makeImage().map(Picture.init)
    }

    /// The picture for the TV: the photo on black, or only black.
    static func compose(_ photo: Picture?) -> Frame? {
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
        canvas.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.interpolationQuality = .high
        if let image = photo?.image {
            let scale = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
            let w = (Double(image.width) * scale).rounded(), h = (Double(image.height) * scale).rounded()
            canvas.draw(image, in: CGRect(x: ((Double(width) - w) / 2).rounded(), y: ((Double(height) - h) / 2).rounded(), width: w, height: h))
        }
        canvas.flush()
        return Frame(buffer: buffer)
    }
}
