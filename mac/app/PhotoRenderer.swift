import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// A photo drawn onto a 4K canvas from its original file, ready to send.
final class RenderedPhoto: @unchecked Sendable {
    let picture: CVPixelBuffer, preview: CGImage
    init(picture: CVPixelBuffer, preview: CGImage) { self.picture = picture; self.preview = preview }
}

enum PhotoRenderer {
    static let width = 3840, height = 2160

    static func render(_ source: CGImageSource) -> RenderedPhoto? {
        // Applies the camera's rotation, and reads only as many pixels as a 4K TV can show.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: width]
        guard let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        guard let picture = made else { return nil }
        for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB),
                             (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            CVBufferSetAttachment(picture, key, value, .shouldPropagate)
        }
        CVPixelBufferLockBaseAddress(picture, [])
        defer { CVPixelBufferUnlockBaseAddress(picture, []) }
        let layout = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let canvas = CGContext(data: CVPixelBufferGetBaseAddress(picture), width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(picture), space: sRGB, bitmapInfo: layout) else { return nil }
        canvas.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        canvas.interpolationQuality = .high
        let scale = min(Double(width) / Double(photo.width), Double(height) / Double(photo.height))
        let w = (Double(photo.width) * scale).rounded(), h = (Double(photo.height) * scale).rounded()
        canvas.draw(photo, in: CGRect(x: ((Double(width) - w) / 2).rounded(), y: ((Double(height) - h) / 2).rounded(), width: w, height: h))

        guard let small = CGContext(data: nil, width: 768, height: 432, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: layout),
              let whole = canvas.makeImage() else { return nil }
        small.interpolationQuality = .medium
        small.draw(whole, in: CGRect(x: 0, y: 0, width: 768, height: 432))
        guard let preview = small.makeImage() else { return nil }
        return RenderedPhoto(picture: picture, preview: preview)
    }
}
