// Sends a drawn phone screen through the real scaling, rotation, compression and server code.
// The picture has a red square in its top-left corner, so a test can tell which way is up.
import AVFoundation
import ImageIO

let server = StreamServer(page: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])), code: "4821", maxBacklog: 16_000_000)
let photoTest = ["photo", "strip"].contains(CommandLine.arguments.last!) // a portrait-stored camera file that must be turned
let sharp = CommandLine.arguments.count > 2 // a Mac screen at full size instead of a turning phone
let video = VideoPipeline(server: server, quality: sharp ? .sharp : .phone)
server.onNeedsKeyFrame = { video.requestKeyFrame() }
print("port", try! server.start(first: photoTest ? 8600 : sharp ? 8500 : 8400)); fflush(stdout)

func picture(_ w: Int, _ h: Int) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
    let buffer = made!
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self), row = CVPixelBufferGetBytesPerRow(buffer) / 4
    for y in 0..<h { for x in 0..<w { base[y * row + x] = x < w / 3 && y < h / 3 ? 0xFFFF0000 : 0xFF2040C0 } }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    return buffer
}

let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)! // split float, as macOS sends
var phase = 0.0
func tone(at time: CMTime, frames: Int) -> CMSampleBuffer {
    let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    pcm.frameLength = AVAudioFrameCount(frames)
    for i in 0..<frames {
        phase += 2 * .pi * 440 / 48000
        for c in 0..<2 { pcm.floatChannelData![c][i] = Float(sin(phase) * 0.4) }
    }
    var sample: CMSampleBuffer?
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
    CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                         formatDescription: format.formatDescription, sampleCount: frames, sampleTimingEntryCount: 1,
                         sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
    CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                                                   bufferList: pcm.audioBufferList)
    CMSampleBufferSetDataReady(sample!)
    return sample!
}

var phone = sharp ? picture(3024, 1964) : picture(1290, 2796)
if sharp { // black and white lines one pixel wide: the finest detail a picture can have
    CVPixelBufferLockBaseAddress(phone, [])
    let base = CVPixelBufferGetBaseAddress(phone)!.assumingMemoryBound(to: UInt32.self), row = CVPixelBufferGetBytesPerRow(phone) / 4
    for y in 1200..<1500 { for x in 1500..<2100 { base[y * row + x] = x % 2 == 0 ? 0xFF000000 : 0xFFFFFFFF } }
    CVPixelBufferUnlockBaseAddress(phone, [])
}
if photoTest {
    let raw = picture(2160, 3840)
    CVPixelBufferLockBaseAddress(raw, [])
    let row = CVPixelBufferGetBytesPerRow(raw), base = CVPixelBufferGetBaseAddress(raw)!.assumingMemoryBound(to: UInt32.self)
    for y in 1500..<2100 { for x in 700..<1000 { base[y * row / 4 + x] = y % 2 == 0 ? 0xFF000000 : 0xFFFFFFFF } }
    let context = CGContext(data: base, width: 2160, height: 3840, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let file = NSMutableData()
    let writer = CGImageDestinationCreateWithData(file, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, [kCGImagePropertyOrientation: 6 as Int, kCGImageDestinationLossyCompressionQuality: 1.0] as [CFString: Any] as CFDictionary)
    precondition(CGImageDestinationFinalize(writer))
    CVPixelBufferUnlockBaseAddress(raw, [])
    let started = Date()
    var strip: Strip?
    if CommandLine.arguments.last == "strip" { // the middle one of three is this photo's own thumbnail; the last has not loaded
        let small = PhotoRenderer.loadThumbnail(CGImageSourceCreateWithData(file, nil)!)!
        strip = Strip(thumbnails: [small, small, nil], current: 1)
    }
    phone = PhotoRenderer.compose(PhotoRenderer.load(CGImageSourceCreateWithData(file, nil)!)!, strip: strip)!.buffer
    // Reports what each stage holds, so a blank picture can be traced.
    CVPixelBufferLockBaseAddress(phone, .readOnly)
    let out = CVPixelBufferGetBaseAddress(phone)!.assumingMemoryBound(to: UInt32.self), outRow = CVPixelBufferGetBytesPerRow(phone) / 4
    let decoded = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(file, nil)!, 0, nil)!
    let report = String(format: "file %d bytes, %dx%d; canvas top-left %08x, top-right %08x, lines %08x %08x\n", file.length, decoded.width, decoded.height,
                        out[20 * outRow + 20], out[20 * outRow + 3820], out[850 * outRow + 1800], out[850 * outRow + 1801])
    CVPixelBufferUnlockBaseAddress(phone, .readOnly)
    FileHandle.standardError.write(Data(report.utf8))
    FileHandle.standardError.write(Data(String(format: "photo prepared in %.2f s\n", Date().timeIntervalSince(started)).utf8))
}

let turns: [CGImagePropertyOrientation] = [.up, .right, .left, .down]
let clock = CMClockGetHostTimeClock(), began = CMClockGetTime(clock)
var soundAt = began, tick = 0
while tick < 30 * 60 {
    let now = CMClockGetTime(clock), t = (now - began).seconds
    video.capture(phone, orientation: sharp ? .up : turns[Int(t / 4) % 4], time: now)
    while soundAt < now {
        server.sendAudio(tone(at: soundAt, frames: 960), timedBy: video)
        soundAt = soundAt + CMTime(value: 960, timescale: 48000)
    }
    tick += 1
    Thread.sleep(forTimeInterval: max(0, Double(tick) / 30 - (CMClockGetTime(clock) - began).seconds))
}
