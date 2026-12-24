import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import VideoToolbox

/// Scales and turns each screen picture for the TV, then compresses it with the phone's video chip.
/// iOS stops a broadcast that uses more than about 50 MB, so at most one captured picture is kept.
final class VideoPipeline {
    struct Quality: Equatable {
        var maxWidth: Int, maxHeight: Int, fps: Int, bitrate: Int
        static let phone = Quality(maxWidth: 1920, maxHeight: 1080, fps: 30, bitrate: 8_000_000)
        static let smooth = Quality(maxWidth: 1920, maxHeight: 1080, fps: 30, bitrate: 16_000_000)
        /// For pictures: every pixel up to 4K, with fewer and better frames.
        static let sharp = Quality(maxWidth: 3840, maxHeight: 2160, fps: 15, bitrate: 40_000_000)
    }

    private let server: StreamServer
    private var quality: Quality
    private let queue = DispatchQueue(label: "video")
    private let muxLock = NSLock()
    private let muxer = FMP4Writer()
    private var parameters: FMP4Writer.Parameters?
    private var wait = 0.0, trouble = 0

    private var last: (image: CVPixelBuffer, orientation: CGImagePropertyOrientation)?
    private var lastTime = CMTime.zero
    private var needsKey = true, paused = false
    private var repeater: DispatchSourceTimer?

    private var encoder: VTCompressionSession?
    private var encoderSize = (width: 0, height: 0)
    private var scaler: VTPixelTransferSession?
    private var rotator: VTPixelRotationSession?
    private var scaledPool: Pool?, rotatedPool: Pool?
    private var framer: VTPixelTransferSession?, framedPool: Pool?
    private var converter: VTPixelTransferSession?, plainPool: Pool?

    /// `framed` adds black bars, so that every picture has a TV's own shape and no TV can stretch it. That takes more memory.
    init(server: StreamServer, quality: Quality = .phone, framed: Bool = false) {
        self.server = server
        self.quality = quality
        if framed {
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &framer)
            if let framer { VTSessionSetProperty(framer, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox) }
        }
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &scaler)
        VTPixelRotationSessionCreate(kCFAllocatorDefault, &rotator)
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &converter)
        if let converter { VTSessionSetProperty(converter, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2) }
        // iOS sends nothing while the screen is still. Repeat the last picture so the TV
        // never runs dry and a TV that has just joined gets something to show.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.repeatIfStill() }
        timer.resume()
        repeater = timer
    }

    func setQuality(_ new: Quality) {
        queue.sync { if new != quality { quality = new; closeEncoder() } }
    }

    /// The size being sent, or nil when nothing is.
    var sentSize: (width: Int, height: Int)? { queue.sync { encoder == nil || paused ? nil : encoderSize } }

    /// How many seconds the latest complete picture took from its capture until it was compressed.
    var keyWait: Double { muxLock.lock(); defer { muxLock.unlock() }; return wait }

    /// The latest error of the encoder since the last complete picture, or 0.
    var error: Int { muxLock.lock(); defer { muxLock.unlock() }; return trouble }
    /// How the video is labelled for the TV.
    var label: String { muxLock.lock(); defer { muxLock.unlock() }; return parameters.map { "\($0.codec) \($0.width)x\($0.height), \($0.colours)" } ?? "none yet" }

    func requestKeyFrame() { queue.async { self.needsKey = true } }

    func streamTime(_ seconds: Double) -> Double? {
        muxLock.lock(); defer { muxLock.unlock() }
        return muxer.streamTime(seconds)
    }

    /// `now` skips the wait that keeps to the frame rate, for a picture that just changed. `whole` makes one that needs
    /// nothing from before it, so that a TV can jump straight to it.
    func capture(_ image: CVPixelBuffer, orientation: CGImagePropertyOrientation, time: CMTime, now: Bool = false, whole: Bool = false) {
        queue.sync {
            guard !paused else { return }
            if whole { needsKey = true }
            last = (image, orientation)
            guard now || (time - lastTime).seconds >= 0.9 / Double(quality.fps) else { return }
            encode(image, orientation, time)
            if whole { queue.async { self.flush() } }
        }
    }

    /// Makes the encoder hand over what it holds. Some keep several pictures to plan ahead, and while the picture
    /// is still, only five a second push them out, so a new photo would come seconds late.
    private func flush() {
        if let encoder { VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid) }
    }

    /// While paused, late pictures are ignored and the last one is no longer repeated.
    func pause() { queue.sync { paused = true; last = nil } }
    func resume() { queue.sync { paused = false; needsKey = true } }

    func stop() {
        queue.sync {
            repeater?.cancel()
            last = nil
            closeEncoder()
        }
    }

    private func repeatIfStill() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        guard let last, (now - lastTime).seconds > 0.15 else { return }
        encode(last.image, last.orientation, now)
        flush()
    }

    private func encode(_ image: CVPixelBuffer, _ orientation: CGImagePropertyOrientation, _ time: CMTime) {
        guard server.viewerCount > 0, time > lastTime, let picture = prepare(image, orientation).flatMap(frame).flatMap(plain) else { return }
        let width = CVPixelBufferGetWidth(picture), height = CVPixelBufferGetHeight(picture)
        if encoder == nil || encoderSize != (width, height) { openEncoder(width, height) }
        guard let encoder else { return }
        if (time - lastTime).seconds > 0.9 { needsKey = true } // after a gap in time, players drop everything up to the next complete picture
        lastTime = time

        let options = needsKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: picture, presentationTimeStamp: time,
                                                     duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [weak self] status, _, sample in
            if status == noErr, let sample { self?.deliver(sample) }
            else if status != noErr { self?.queue.async { self?.failed(status, encoder) } }
        }
        if status == noErr { needsKey = false } else { failed(status, encoder) }
    }

    /// The next picture opens a new encoder, which makes a complete one first.
    private func failed(_ status: OSStatus, _ which: VTCompressionSession) {
        muxLock.lock(); trouble = Int(status); muxLock.unlock()
        if encoder === which { closeEncoder() }
    }

    // MARK: Shape

    private func prepare(_ image: CVPixelBuffer, _ orientation: CGImagePropertyOrientation) -> CVPixelBuffer? {
        let rotation: CFString?
        switch orientation {
        case .right, .rightMirrored: rotation = kVTRotation_CW90
        case .left, .leftMirrored: rotation = kVTRotation_CCW90
        case .down, .downMirrored: rotation = kVTRotation_180
        default: rotation = nil
        }
        let sideways = rotation == kVTRotation_CW90 || rotation == kVTRotation_CCW90
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let tvHeight = server.viewerMaxHeight // a TV that cannot play 4K gets 1080p
        let maxW = min(quality.maxWidth, tvHeight * 16 / 9), maxH = min(quality.maxHeight, tvHeight)
        let limitW = sideways ? maxH : maxW, limitH = sideways ? maxW : maxH
        let scale = min(1, Double(limitW) / Double(w), Double(limitH) / Double(h))
        let sw = Int(Double(w) * scale) & ~1, sh = Int(Double(h) * scale) & ~1

        var picture = image
        if sw != w || sh != h {
            if scaledPool?.matches(sw, sh) != true { scaledPool = Pool(sw, sh) }
            guard let scaler, let out = scaledPool?.next(),
                  VTPixelTransferSessionTransferImage(scaler, from: picture, to: out) == noErr else { return nil }
            picture = out
        }
        guard let rotation else { return picture }
        let rw = sideways ? sh : sw, rh = sideways ? sw : sh
        if rotatedPool?.matches(rw, rh) != true { rotatedPool = Pool(rw, rh) }
        guard let rotator, let out = rotatedPool?.next() else { return nil }
        VTSessionSetProperty(rotator, key: kVTPixelRotationPropertyKey_Rotation, value: rotation)
        return VTPixelRotationSessionRotateImage(rotator, picture, out) == noErr ? out : nil
    }

    /// Puts the picture, pixel for pixel, in the middle of the smallest black 16:9 one that holds it.
    private func frame(_ picture: CVPixelBuffer) -> CVPixelBuffer? {
        guard let framer else { return picture }
        let w = CVPixelBufferGetWidth(picture), h = CVPixelBufferGetHeight(picture)
        func even(_ n: Int) -> Int { (n + 1) & ~1 }
        let fw = max(w, even((h * 16 + 8) / 9)), fh = max(h, even((w * 9 + 15) / 16))
        // One side stays as it is; the other grows. Shapes this close to 16:9 already are left alone.
        let size = w * 9 > h * 16 ? (w, fh) : (fw, h)
        guard size.0 - w > 2 || size.1 - h > 2 else { return picture }
        if framedPool?.matches(size.0, size.1) != true { framedPool = Pool(size.0, size.1) }
        guard let out = framedPool?.next() else { return nil }
        return VTPixelTransferSessionTransferImage(framer, from: picture, to: out) == noErr ? out : nil
    }

    /// The picture as every TV expects video: limited range and BT.709. Left to itself, an encoder given RGB picks the range and the
    /// labels, and a TV that guesses them wrong shows the picture too bright.
    private func plain(_ picture: CVPixelBuffer) -> CVPixelBuffer? {
        var out = picture
        if CVPixelBufferGetPixelFormatType(picture) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
            let w = CVPixelBufferGetWidth(picture), h = CVPixelBufferGetHeight(picture)
            if plainPool?.matches(w, h) != true { plainPool = Pool(w, h) }
            guard let converter, let made = plainPool?.next() else { return nil }
            CVBufferSetAttachment(made, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            guard VTPixelTransferSessionTransferImage(converter, from: picture, to: made) == noErr else { return nil }
            out = made
        }
        // sRGB is what screens and photos use, but video has no common word for it. TVs show it right as BT.709, unconverted.
        if CVBufferCopyAttachment(out, kCVImageBufferTransferFunctionKey, nil) as? String == kCVImageBufferTransferFunction_sRGB as String {
            CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        }
        return out
    }

    // MARK: Compression

    private func openEncoder(_ width: Int, _ height: Int) {
        closeEncoder()
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let session else { muxLock.lock(); trouble = Int(status); muxLock.unlock(); return }
        func set(_ key: CFString, _ value: CFTypeRef) { VTSessionSetProperty(session, key: key, value: value) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(kVTCompressionPropertyKey_ProfileLevel, quality.maxHeight > 1080 ? kVTProfileLevel_H264_High_AutoLevel : kVTProfileLevel_H264_Main_4_0)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, quality.fps as CFNumber)
        set(kVTCompressionPropertyKey_AverageBitRate, quality.bitrate as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 4 as CFNumber)
        // The colours follow BT.709. Said out loud, because some TVs take 4K without a word to be BT.2020.
        // Not the transfer function: photos and screens come labelled sRGB, and the encoder would darken them to convert.
        set(kVTCompressionPropertyKey_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(session)
        encoder = session
        encoderSize = (width, height)
        needsKey = true
    }

    private func closeEncoder() {
        guard let encoder else { return }
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(encoder)
        self.encoder = nil
    }

    private func deliver(_ sample: CMSampleBuffer) {
        guard let frame = try? sample.dataBuffer?.dataBytes(), let format = sample.formatDescription else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true

        muxLock.lock(); defer { muxLock.unlock() }
        if isKey { trouble = 0; wait = (CMClockGetTime(CMClockGetHostTimeClock()) - sample.presentationTimeStamp).seconds }
        if isKey, let sps = parameterSet(format, 0), let pps = parameterSet(format, 1), sps.count > 3 {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            let now = FMP4Writer.Parameters(sps: sps, pps: pps, width: Int(size.width), height: Int(size.height))
            if now != parameters { parameters = now; server.setVideo(now) }
        }
        server.sendVideo(muxer.fragment(frame: frame, time: sample.presentationTimeStamp.seconds, isKey: isKey), isKey: isKey)
    }

    private func parameterSet(_ format: CMFormatDescription, _ index: Int) -> [UInt8]? {
        var pointer: UnsafePointer<UInt8>?, size = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                                        parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        guard status == noErr, let pointer else { return nil }
        return Array(UnsafeBufferPointer(start: pointer, count: size))
    }
}

/// Reuses picture memory instead of allocating it 30 times a second.
private final class Pool {
    private let width: Int, height: Int
    private var pool: CVPixelBufferPool?

    init(_ width: Int, _ height: Int) {
        self.width = width; self.height = height
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
    }

    func matches(_ w: Int, _ h: Int) -> Bool { w == width && h == height }

    func next() -> CVPixelBuffer? {
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }
}
