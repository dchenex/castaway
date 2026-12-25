// Measures what this app does to a picture on its way to the TV: scaling first, then the video encoder. No windows.
// look colours         only checks that greys and colours arrive as they left, and fails if not.
// look                 prints numbers too, and writes what came out as PNG crops into the current folder.
// Photos go to the TV as JPEG files. Only screens and videos go through the encoder.
import AVFoundation
import ImageIO

let W = 3840, H = 2160
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
func line(_ text: String) { print(text); fflush(stdout) }
func f(_ n: Double, _ places: Int = 1) -> String { String(format: "%.\(places)f", n) }

/// Brightness and colour as video keeps them: 16 to 235, and 128 for no colour.
struct Planes { var w: Int, h: Int, y: [UInt8], cb: [UInt8], cr: [UInt8] }

func drawn(_ w: Int, _ h: Int, _ paint: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    paint(c)
    return c.makeImage()!
}
func fill(_ c: CGContext, _ r: Int, _ g: Int, _ b: Int, _ x: Int, _ y: Int, _ w: Int, _ h: Int) { // counted from the top
    c.setFillColor(CGColor(colorSpace: sRGB, components: [CGFloat(r) / 255, CGFloat(g) / 255, CGFloat(b) / 255, 1])!)
    c.fill(CGRect(x: x, y: c.height - y - h, width: w, height: h))
}
/// What the TV gets of a photo: from a file, as the browser delivers it, through the app's own reading and drawing. In 4K.
func composed(_ image: CGImage) -> CVPixelBuffer {
    let file = NSMutableData(), writer = CGImageDestinationCreateWithData(file, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, image, nil); CGImageDestinationFinalize(writer)
    let copy = PhotoRenderer.still(PhotoRenderer.load(CGImageSourceCreateWithData(file, nil)!), large: true)!
    return buffer(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(copy as CFData, nil)!, 0, nil)!)
}
/// The same picture as a screen would arrive.
func buffer(_ image: CGImage) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
    let b = made!
    for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB),
                         (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] { CVBufferSetAttachment(b, key, value, .shouldPropagate) }
    CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return b
}
func luma(_ b: CVPixelBuffer) -> Planes { // from RGB, by the rule HD and 4K video use (BT.709)
    CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
    let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    var y = [UInt8](repeating: 0, count: w * h)
    for j in 0..<h { for i in 0..<w {
        let p = base + j * row + i * 4
        y[j * w + i] = UInt8(min(255, 16.5 + (0.0722 * Double(p[0]) + 0.7152 * Double(p[1]) + 0.2126 * Double(p[2])) * 219 / 255))
    } }
    return Planes(w: w, h: h, y: y, cb: [], cr: [])
}
func planes(_ b: CVPixelBuffer) -> Planes {
    CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b)
    let a = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self), ar = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
    let c = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.assumingMemoryBound(to: UInt8.self), cr = CVPixelBufferGetBytesPerRowOfPlane(b, 1)
    var out = Planes(w: w, h: h, y: [], cb: [], cr: [])
    for j in 0..<h { out.y.append(contentsOf: UnsafeBufferPointer(start: a + j * ar, count: w)) }
    for j in 0..<h / 2 { for i in 0..<w / 2 { out.cb.append(c[j * cr + i * 2]); out.cr.append(c[j * cr + i * 2 + 1]) } }
    return out
}
func mean(_ plane: [UInt8], _ width: Int, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Double {
    var sum = 0; for j in y..<y + h { for i in x..<x + w { sum += Int(plane[j * width + i]) } }
    return Double(sum) / Double(w * h)
}
/// How far the brightness goes past both sides of an upright edge at `x`, in levels. That is what a halo is.
func halo(_ p: Planes, at x: Int, _ y: Int, _ h: Int) -> String {
    let columns = (x - 40..<x + 40).map { mean(p.y, p.w, $0, y, 1, h) }
    let left = columns[0..<16].reduce(0, +) / 16, right = columns[64..<80].reduce(0, +) / 16
    let past = max(columns.max()! - max(left, right), min(left, right) - columns.min()!)
    let soft = columns.filter { $0 > min(left, right) + abs(right - left) * 0.1 && $0 < max(left, right) - abs(right - left) * 0.1 }.count
    return "goes \(f(past)) past (\(f(past / max(1, abs(right - left)) * 100))% of the step), \(soft) dots wide"
}
/// Fine detail: how much each dot differs from its four neighbours. More than went in means sharpened, less means blurred.
func detail(_ p: Planes) -> Double {
    var sum = 0.0
    for j in stride(from: 1, to: p.h - 1, by: 2) { for i in 1..<p.w - 1 {
        let k = j * p.w + i, d = 4 * Int(p.y[k]) - Int(p.y[k - 1]) - Int(p.y[k + 1]) - Int(p.y[k - p.w]) - Int(p.y[k + p.w])
        sum += Double(d * d)
    } }
    return (sum / Double(p.w * p.h / 2)).squareRoot()
}
func psnr(_ a: Planes, _ b: Planes) -> Double {
    var sum = 0; for i in 0..<a.y.count { let d = Int(a.y[i]) - Int(b.y[i]); sum += d * d }
    return 10 * log10(219 * 219 / max(0.0001, Double(sum) / Double(a.y.count)))
}
func save(_ p: Planes, _ name: String, _ x: Int, _ y: Int, _ w: Int, _ h: Int, enlarged k: Int = 4) {
    var grey = [UInt8](); grey.reserveCapacity(w * h * k * k)
    for j in 0..<h * k { for i in 0..<w * k { grey.append(UInt8(max(0, min(255, (Int(p.y[(y + j / k) * p.w + x + i / k]) - 16) * 255 / 219)))) } }
    let image = CGImage(width: w * k, height: h * k, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w * k, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: [], provider: CGDataProvider(data: Data(grey) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let to = CGImageDestinationCreateWithURL(URL(fileURLWithPath: name) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(to, image, nil); CGImageDestinationFinalize(to)
}

/// What the H.264 stream itself says about its colours: primaries, transfer function and matrix. BT.709 is 1, 1, 1, and 2 is "not said".
func coloursInside(_ setup: Data) -> [Int]? {
    guard let c = setup.range(of: Data("avcC".utf8)) else { return nil }
    let b = [UInt8](setup[c.upperBound...]), sps = b[8..<8 + Int(b[6]) * 256 + Int(b[7])]
    var bits: [UInt8] = [], zeros = 0, at = 0
    for x in sps.dropFirst() {
        if zeros >= 2, x == 3 { zeros = 0; continue }
        for i in (0..<8).reversed() { bits.append(x >> UInt8(i) & 1) }
        zeros = x == 0 ? zeros + 1 : 0
    }
    func u(_ n: Int) -> Int { var v = 0; for _ in 0..<n { v = v << 1 | (at < bits.count ? Int(bits[at]) : 1); at += 1 }; return v }
    func ue() -> Int { var n = 0; while n < 32, u(1) == 0 { n += 1 }; return (1 << n) - 1 + u(n) }
    let profile = u(8); _ = u(16); _ = ue()
    if profile == 100 { _ = ue(); _ = ue(); _ = ue(); _ = u(1); if u(1) == 1 { return nil } }
    _ = ue(); let order = ue()
    if order == 0 { _ = ue() } else if order == 1 { return nil }
    _ = ue(); _ = u(1); _ = ue(); _ = ue()
    if u(1) == 0 { _ = u(1) }
    _ = u(1)
    if u(1) == 1 { for _ in 0..<4 { _ = ue() } }
    guard u(1) == 1 else { return nil }
    if u(1) == 1, u(8) == 255 { _ = u(32) }
    if u(1) == 1 { _ = u(1) }
    guard u(1) == 1 else { return nil }
    _ = u(4)
    return u(1) == 1 ? [u(8), u(8), u(8)] : nil
}
var inside: [Int]? // of the latest stream

/// Things that another thread fills in.
final class Box: @unchecked Sendable {
    private let lock = NSLock(); private var held = Data()
    var bytes: Data { lock.lock(); defer { lock.unlock() }; return held }
    func add(_ more: ArraySlice<UInt8>) { lock.lock(); held.append(contentsOf: more); lock.unlock() }
    var track: AVAssetTrack?, format: CMFormatDescription?
}

/// Sends a picture through the real encoder and server, collects the stream as a TV would, and plays it back.
func throughTheStream(_ picture: CVPixelBuffer, _ name: String, port first: UInt16, seconds: UInt32 = 4) -> (first: Planes, settled: Planes) {
    let server = StreamServer(page: Data(), code: "4821", maxBacklog: 64_000_000)
    let video = VideoPipeline(server: server, quality: .sharp, framed: true)
    server.onNeedsKeyFrame = { video.requestKeyFrame() }
    let port = try! server.start(first: first)
    let box = Box()
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var to = sockaddr_in(); to.sin_family = sa_family_t(AF_INET); to.sin_port = port.bigEndian; to.sin_addr.s_addr = inet_addr("127.0.0.1")
    precondition(withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0)
    let ask = "GET /stream?code=4821&max=2160&px=3840 HTTP/1.1\r\n\r\n"; send(fd, ask, ask.utf8.count, 0)
    Thread.detachNewThread {
        var chunk = [UInt8](repeating: 0, count: 1 << 20)
        while true { let n = recv(fd, &chunk, chunk.count, 0); if n <= 0 { return }; box.add(chunk[0..<n]) }
    }
    while server.viewerCount == 0 { usleep(20_000) }
    video.capture(picture, orientation: .up, time: CMClockGetTime(CMClockGetHostTimeClock()), now: true, whole: true)
    sleep(seconds); video.stop(); usleep(300_000); server.stop(); close(fd)

    let all = box.bytes
    var at = all.range(of: Data("\r\n\r\n".utf8))!.upperBound, film = Data(), sizes: [Int] = [], hasSetup = false
    while at + 5 <= all.count {
        let type = all[at], size = all[at + 1..<at + 5].reduce(0) { $0 << 8 | Int($1) }
        guard at + 5 + size <= all.count else { break }
        let body = all[at + 5..<at + 5 + size]; at += 5 + size
        if type == 1 { line("\(name): codec \(String(decoding: body, as: UTF8.self))") }
        if type == 2, !hasSetup, let c = body.range(of: Data("avcC".utf8)) { line("\(name): setup \(body[c.upperBound..<min(body.endIndex, c.upperBound + 60)].map { String(format: "%02x", $0) }.joined())") }
        if type == 2, !hasSetup { inside = coloursInside(Data(body)); hasSetup = true; film += body } // the same one comes with every complete picture
        if type == 3 { film += body; sizes.append(size) }
    }
    line("\(name): \(sizes.count) pictures, kB each: \(sizes.prefix(24).map { String($0 / 1000) }.joined(separator: " "))")
    let file = URL(fileURLWithPath: "\(name).mp4"); try! film.write(to: file)
    let asset = AVURLAsset(url: file), done = DispatchSemaphore(value: 0)
    Task.detached {
        box.track = try! await asset.loadTracks(withMediaType: .video)[0]
        box.format = try! await box.track!.load(.formatDescriptions)[0]
        done.signal()
    }
    done.wait()
    let track = box.track!, format = box.format!
    let tags = CMFormatDescriptionGetExtensions(format) as! [String: Any]
    line("\(name): tagged \(["CVImageBufferColorPrimaries", "CVImageBufferTransferFunction", "CVImageBufferYCbCrMatrix", "FullRangeVideo"].map { "\($0.replacingOccurrences(of: "CVImageBuffer", with: "")) \(tags[$0] ?? "not said")" }.joined(separator: ", "))")
    let reader = try! AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
    reader.add(output); reader.startReading()
    var one: Planes?, last: CVPixelBuffer?
    while let sample = output.copyNextSampleBuffer() { if let image = sample.imageBuffer { if one == nil { one = planes(image) }; last = image } }
    if reader.status == .failed { line("\(name): could not play it back: \(String(describing: reader.error))") }
    return (one!, planes(last!))
}

// 0. Colours, for every kind of picture the app sends. A photo goes out as a JPEG file; screens and videos as video, with labels.
let shades = [(26, 26, 26), (77, 77, 77), (104, 104, 104), (160, 160, 160), (128, 90, 70), (70, 110, 150), (200, 60, 50), (255, 255, 255)]
func video(_ c: (Int, Int, Int), _ kr: Double, _ kb: Double) -> [Double] {
    let r = Double(c.0), g = Double(c.1), b = Double(c.2), y = kr * r + (1 - kr - kb) * g + kb * b
    return [16 + y * 219 / 255, 128 + (b - y) / (2 - 2 * kb) * 224 / 255, 128 + (r - y) / (2 - 2 * kr) * 224 / 255]
}
func labelled(_ primaries: CFString, _ transfer: CFString, _ matrix: CFString, _ kr: Double, _ kb: Double) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
    let b = made!
    for (key, value) in [(kCVImageBufferColorPrimariesKey, primaries), (kCVImageBufferTransferFunctionKey, transfer), (kCVImageBufferYCbCrMatrixKey, matrix)] { CVBufferSetAttachment(b, key, value, .shouldPropagate) }
    CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let y = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self), c = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.assumingMemoryBound(to: UInt8.self)
    let yr = CVPixelBufferGetBytesPerRowOfPlane(b, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(b, 1), values = shades.map { video($0, kr, kb).map { UInt8($0.rounded()) } }
    for j in 0..<1080 { for i in 0..<1920 { y[j * yr + i] = values[i / 240][0] } }
    for j in 0..<540 { for i in 0..<960 { c[j * cr + i * 2] = values[i / 120][1]; c[j * cr + i * 2 + 1] = values[i / 120][2] } }
    return b
}
func checkColours() -> Bool {
    let p709 = kCVImageBufferColorPrimaries_ITU_R_709_2, m709 = kCVImageBufferYCbCrMatrix_ITU_R_709_2, t709 = kCVImageBufferTransferFunction_ITU_R_709_2
    let photo = composed(drawn(1920, 1080) { c in for (i, s) in shades.enumerated() { fill(c, s.0, s.1, s.2, i * 240, 0, 240, 1080) } })
    let kinds: [(String, CVPixelBuffer, Double)] = [ // and how many levels it may be off
        ("a screen", labelled(p709, kCVImageBufferTransferFunction_sRGB, m709, 0.2126, 0.0722), 2),
        ("an HD video", labelled(p709, t709, m709, 0.2126, 0.0722), 2),
        ("a small video, BT.601", labelled(kCVImageBufferColorPrimaries_SMPTE_C, t709, kCVImageBufferYCbCrMatrix_ITU_R_601_4, 0.299, 0.114), 2),
        ("a phone video, BT.2020 HLG", labelled(kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_ITU_R_2100_HLG, kCVImageBufferYCbCrMatrix_ITU_R_2020, 0.2627, 0.0593), 2),
    ]
    let inPhoto = luma(photo)
    var photoOff = 0.0
    for (i, s) in shades.enumerated() { photoOff = max(photoOff, abs(mean(inPhoto.y, W, i * 480 + 120, H / 3, 200, 200) - video(s, 0.2126, 0.0722)[0])) }
    var good = photoOff <= 2
    line("\(good ? "ok" : "FAIL") a photo: brightness at most \(f(photoOff)) off")
    for (i, (name, picture, limit)) in kinds.enumerated() {
        let p = throughTheStream(picture, "colours-\(i)", port: 8640 + UInt16(i) * 5, seconds: 1).first
        let got = (0..<8).map { k in [mean(p.y, p.w, (k * 240 + 60) * p.w / 1920, p.h / 3, 100, 100), mean(p.cb, p.w / 2, (k * 240 + 60) * p.w / 3840, p.h / 6, 50, 50), mean(p.cr, p.w / 2, (k * 240 + 60) * p.w / 3840, p.h / 6, 50, 50)] }
        let off = zip(shades, got).map { s, g in zip(video(s, 0.2126, 0.0722), g).map { abs($0 - $1) }.max()! }.max()!
        let said = inside.map { "\($0)" } ?? "nothing", bad = off > limit || inside?.first != 1 || inside?.last != 1
        if bad { good = false }
        line("\(bad ? "FAIL" : limit == .infinity ? "note" : "ok") \(name): at most \(f(off)) off, stream says \(said). Got \(got.map { $0.map { f($0, 0) }.joined(separator: ",") }.joined(separator: " "))")
    }
    line("right by BT.709: \(shades.map { video($0, 0.2126, 0.0722).map { f($0, 0) }.joined(separator: ",") }.joined(separator: " "))")
    return good
}
let coloursAreRight = checkColours()
if CommandLine.arguments.dropFirst().first == "colours" { exit(coloursAreRight ? 0 : 1) }

// 1. Scaling. An edge between two greys, from a photo that is larger than the TV, exactly right, and smaller.
for (what, w, h) in [("shrunk from 6000x3375", 6000, 3375), ("not scaled", 3840, 2160), ("enlarged from 1920x1080", 1920, 1080), ("enlarged from 1200x675", 1200, 675)] {
    let edge = drawn(w, h) { fill($0, 64, 64, 64, 0, 0, w, h); fill($0, 192, 192, 192, w / 2, 0, w / 2, h) }
    line("scaling, \(what): the edge \(halo(luma(composed(edge)), at: W / 2, 900, 200))")
}
do {
    let edge = drawn(W, H) { fill($0, 64, 64, 64, 0, 0, W, H); fill($0, 192, 192, 192, W / 2, 0, W / 2, H) }
    let small = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(PhotoRenderer.still(Picture(image: edge))! as CFData, nil)!, 0, nil)!
    line("the small copy, shown for a moment and enlarged by the TV: the edge \(halo(luma(composed(small)), at: W / 2, 900, 200)) after enlarging it here")
}

// 2. The encoder, with a chart.
let bars = [(255, 255, 255), (255, 255, 0), (0, 255, 255), (0, 255, 0), (255, 0, 255), (255, 0, 0), (0, 0, 255), (128, 90, 70)]
let steps = [(64, 192), (0, 255), (110, 140)]
let chart = drawn(W, H) { c in
    fill(c, 128, 128, 128, 0, 0, W, H)
    for i in 0..<16 { fill(c, i * 17, i * 17, i * 17, i * 240, 0, 240, 400) }
    for (i, b) in bars.enumerated() { fill(c, b.0, b.1, b.2, i * 480, 400, 480, 400) }
    for (i, s) in steps.enumerated() { fill(c, s.0, s.0, s.0, i * 1280, 800, 640, 600); fill(c, s.1, s.1, s.1, i * 1280 + 640, 800, 640, 600) }
    for (i, gap) in [2, 4, 8].enumerated() { for x in stride(from: i * 1280 + 100, to: i * 1280 + 1180, by: gap) { fill(c, 235, 235, 235, x, 1500, gap / 2, 500) } }
}
let before = buffer(chart), source = luma(before), coded = throughTheStream(before, "chart", port: 8600)
for (when, p) in [("first", coded.first), ("settled", coded.settled)] {
    line("chart, \(when): \(p.w)x\(p.h), PSNR \(f(psnr(source, p))) dB, detail \(f(detail(p) / detail(source) * 100))% of what went in")
    line("  greys, wanted then got: " + (0..<16).map { "\(f(mean(source.y, W, $0 * 240 + 60, 100, 120, 200), 0))/\(f(mean(p.y, W, $0 * 240 + 60, 100, 120, 200)))" }.joined(separator: " "))
    for (i, b) in bars.enumerated() {
        let r = Double(b.0), g = Double(b.1), l = Double(b.2)
        func want(_ kr: Double, _ kb: Double) -> String {
            let y = kr * r + (1 - kr - kb) * g + kb * l
            return "\(f(16 + y * 219 / 255, 0)),\(f(128 + (l - y) / (2 - 2 * kb) * 224 / 255, 0)),\(f(128 + (r - y) / (2 - 2 * kr) * 224 / 255, 0))"
        }
        line("  colour \(b): got \(f(mean(p.y, W, i * 480 + 100, 500, 200, 200), 0)),\(f(mean(p.cb, W / 2, i * 240 + 50, 250, 100, 100), 0)),\(f(mean(p.cr, W / 2, i * 240 + 50, 250, 100, 100), 0)); right by BT.709 \(want(0.2126, 0.0722)), by BT.601 \(want(0.299, 0.114))")
    }
    for (i, s) in steps.enumerated() { line("  edge \(s.0) to \(s.1): \(halo(p, at: i * 1280 + 640, 1000, 200))") }
    for (i, gap) in [2, 4, 8].enumerated() { // contrast of fine lines, away from their ends
        func swing(_ q: Planes) -> Double { let c = (0..<gap * 20).map { mean(q.y, W, i * 1280 + 500 + $0, 1600, 1, 200) }; return c.max()! - c.min()! }
        line("  lines \(gap / 2) dots wide: contrast \(f(swing(p))) of \(f(swing(source)))")
    }
    save(p, "chart-\(when).png", 600, 960, 100, 60, enlarged: 8)
}

line("DONE")
