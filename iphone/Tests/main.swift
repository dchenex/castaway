// Stands in for the iPhone: feeds recorded H.264 and a tone through the real server and MP4 code.
import Foundation

struct Clip { var frames: [(data: Data, key: Bool)] = [], p = FMP4Writer.Parameters(sps: [], pps: [], width: 0, height: 0) }

func load(_ file: String, _ w: Int, _ h: Int) -> Clip {
    let b = [UInt8](try! Data(contentsOf: URL(fileURLWithPath: file)))
    var starts: [(Int, Int)] = [], i = 0 // (start of code, start of unit)
    while i + 3 < b.count {
        if b[i] == 0, b[i+1] == 0, b[i+2] == 1 { starts.append((i > 0 && b[i-1] == 0 ? i - 1 : i, i + 3)); i += 3 } else { i += 1 }
    }
    var clip = Clip(), frame = Data(), key = false
    clip.p.width = w; clip.p.height = h
    func flush() { if !frame.isEmpty { clip.frames.append((frame, key)) }; frame = Data(); key = false }
    for (n, s) in starts.enumerated() {
        let unit = Array(b[s.1..<(n + 1 < starts.count ? starts[n+1].0 : b.count)])
        switch unit[0] & 31 {
        case 9: flush()
        case 7: clip.p.sps = unit
        case 8: clip.p.pps = unit
        case 1, 5: key = key || unit[0] & 31 == 5; frame += u32(UInt32(unit.count)) + Data(unit)
        default: break
        }
    }
    flush()
    return clip
}

// Unit checks
let be: [UInt8] = [0x01, 0x02, 0xFF, 0xFE]
be.withUnsafeBytes { raw in
    let out = PCMLayout(isFloat: false, isBigEndian: true, bits: 16, channels: 2, isInterleaved: true).stereo16([raw])!
    precondition([UInt8](out) == [0x02, 0x01, 0xFE, 0xFF], "big-endian stereo")
    let mono = PCMLayout(isFloat: false, isBigEndian: true, bits: 16, channels: 1, isInterleaved: true).stereo16([raw])!
    precondition([UInt8](mono) == [2, 1, 2, 1, 0xFE, 0xFF, 0xFE, 0xFF], "mono is doubled")
}
let l: [Float] = [1, -2], r: [Float] = [0, 0.5]
l.withUnsafeBytes { lb in r.withUnsafeBytes { rb in
    let out = PCMLayout(isFloat: true, isBigEndian: false, bits: 32, channels: 2, isInterleaved: false).stereo16([lb, rb])!
    precondition(out.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) } == [32767, 0, -32767, 16383], "split float is clamped")
} }

let args = CommandLine.arguments // page, portrait clip, landscape clip
let clips = [load(args[2], 498, 1080), load(args[3], 1920, 886)]
let server = StreamServer(page: try! Data(contentsOf: URL(fileURLWithPath: args[1])), code: "4821")
let lock = NSLock(); var wantKey = false
server.onNeedsKeyFrame = { lock.lock(); wantKey = true; lock.unlock() }
// A small copy of a new photo, two and a half seconds before the video has it.
let copy = ProcessInfo.processInfo.environment["STILL"].map { try! Data(contentsOf: URL(fileURLWithPath: $0)) }
print("the clips say:", clips.map(\.p.colours))
if let known = ProcessInfo.processInfo.environment["COLOURS"] { precondition(clips.map(\.p.colours).joined(separator: "; ") == known, "colours read wrong") }
server.onReport = { print("report", $0); fflush(stdout) }
print("port", try! server.start(first: 8300)); fflush(stdout)

let mux = FMP4Writer(), began = Date()
func now() -> Double { Date().timeIntervalSince(began) + 5000 }
var tick = 0, phase = 0.0, audioAt = now(), at = 0, which = 0
while Date().timeIntervalSince(began) < 60 {
    Thread.sleep(forTimeInterval: max(0, Double(tick) / 30 - Date().timeIntervalSince(began))); tick += 1
    let t = Date().timeIntervalSince(began)
    // Turn the phone every 8 seconds; slow to 6 pictures a second for a while, like a still screen.
    let turn = Int(t / 8) % 2
    if turn != which { which = turn; at = 0 }
    let still = Int(t) % 8 >= 5
    if !still || tick % 5 == 0 {
        if server.viewerCount > 0 {
            lock.lock(); let k = wantKey; wantKey = false; lock.unlock()
            if k { at = 0 }
            let c = clips[which], f = c.frames[at % c.frames.count]; at += 1
            if f.key { server.setVideo(c.p) }
            server.sendVideo(mux.fragment(frame: f.data, time: now(), isKey: f.key), isKey: f.key)
        }
    }
    if let copy, server.viewerCount > 0 {
        if tick % 240 == 150 { server.sendStill(copy, id: UInt32(tick), time: .infinity) }
        if tick % 240 == 225, let time = mux.streamTime(now()) { server.sendStill(Data(), id: UInt32(tick - 75), time: time) }
    }
    while audioAt < now() { // 1024-sample big-endian blocks, as iOS sends
        var raw = [UInt8]()
        for _ in 0..<1024 { phase += 2 * .pi * 440 / 44100; let s = UInt16(bitPattern: Int16(sin(phase) * 12000)); for _ in 0..<2 { raw += [UInt8(s >> 8), UInt8(s & 255)] } }
        if let time = mux.streamTime(audioAt) {
            let pcm = raw.withUnsafeBytes { PCMLayout(isFloat: false, isBigEndian: true, bits: 16, channels: 2, isInterleaved: true).stereo16([$0])! }
            server.sendAudio(pcm, rate: 44100, time: time)
        }
        audioAt += 1024.0 / 44100
    }
}
server.stop()
