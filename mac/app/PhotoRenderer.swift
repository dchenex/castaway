import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Pictures passed between background work and the window. CGImage never changes once made.
struct Picture: @unchecked Sendable { let image: CGImage }
struct Frame: @unchecked Sendable { let buffer: CVPixelBuffer }

/// The thumbnails along the bottom of the TV while browsing. A nil one has not loaded yet.
struct Strip: Sendable { var thumbnails: [Picture?]; var current: Int }

/// Draws photos onto a 4K canvas from their original files.
enum PhotoRenderer {
    static let width = 3840, height = 2160, stripHeight = 300
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let layout = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// Reads a photo upright and fully decoded, with no more pixels than a 4K TV can show.
    static func load(_ source: CGImageSource) -> Picture? {
        guard let photo = thumbnail(source, longestSide: width, exact: true) else { return nil }
        let scale = min(1, Double(width) / Double(photo.width), Double(height) / Double(photo.height))
        return copy(photo, Int((Double(photo.width) * scale).rounded()), Int((Double(photo.height) * scale).rounded()))
    }

    static func loadThumbnail(_ source: CGImageSource) -> Picture? {
        thumbnail(source, longestSide: 400, exact: false).flatMap { copy($0, $0.width, $0.height) }
    }

    private static func thumbnail(_ source: CGImageSource, longestSide: Int, exact: Bool) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            exact ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ] as CFDictionary)
    }

    private static func copy(_ image: CGImage, _ w: Int, _ h: Int) -> Picture? {
        guard let canvas = CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: layout) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        return canvas.makeImage().map(Picture.init)
    }

    /// The picture for the TV: the photo alone, or above the strip of thumbnails.
    static func compose(_ photo: Picture, strip: Strip?) -> Frame? {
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
        let bottom = strip == nil ? 0 : stripHeight // Core Graphics counts up from the bottom
        draw(photo.image, in: CGRect(x: 0, y: bottom, width: width, height: height - bottom), on: canvas)
        if let strip { draw(strip, on: canvas) }
        canvas.flush()
        return Frame(buffer: buffer)
    }

    private static func draw(_ image: CGImage, in area: CGRect, on canvas: CGContext) {
        let scale = min(area.width / Double(image.width), area.height / Double(image.height))
        let w = (Double(image.width) * scale).rounded(), h = (Double(image.height) * scale).rounded()
        canvas.draw(image, in: CGRect(x: (area.midX - w / 2).rounded(), y: (area.midY - h / 2).rounded(), width: w, height: h))
    }

    private static func draw(_ strip: Strip, on canvas: CGContext) {
        let cell = 280.0, gap = 24.0, step = cell + gap, total = Double(strip.thumbnails.count) * step - gap
        // Keep the current photo in the middle, but stop at the ends of the strip.
        let centred = Double(width) / 2 - Double(strip.current) * step - cell / 2
        let left = total < Double(width) - 80 ? (Double(width) - total) / 2 : min(40, max(Double(width) - 40 - total, centred))
        for (i, picture) in strip.thumbnails.enumerated() {
            let box = CGRect(x: left + Double(i) * step, y: 40, width: cell, height: Double(stripHeight) - 80)
            guard box.maxX > 0, box.minX < Double(width) else { continue }
            canvas.saveGState()
            canvas.clip(to: box)
            canvas.setFillColor(CGColor(red: 0.16, green: 0.16, blue: 0.17, alpha: 1))
            canvas.fill(box)
            if let image = picture?.image { // fill the box, trimming what does not fit
                let scale = max(box.width / Double(image.width), box.height / Double(image.height))
                let w = Double(image.width) * scale, h = Double(image.height) * scale
                canvas.draw(image, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
            }
            canvas.restoreGState()
            if i == strip.current {
                canvas.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                canvas.stroke(box.insetBy(dx: -8, dy: -8), width: 10)
            }
        }
    }
}
