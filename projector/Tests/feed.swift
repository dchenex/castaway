// Stands in for the Mac: sends one still 4K picture, over and over, through the real server and MP4 code.
import Foundation

@main struct Feed {
    struct Clip { let p: FMP4Writer.Parameters, frames: [(data: Data, key: Bool)] }

    static func load(_ file: String, _ width: Int, _ height: Int) throws -> Clip {
        let b = [UInt8](try Data(contentsOf: URL(fileURLWithPath: file)))
        var starts: [Int] = [], i = 0
        while i + 3 < b.count { if b[i] == 0, b[i+1] == 0, b[i+2] == 1 { starts.append(i + 3); i += 3 } else { i += 1 } }
        var p = FMP4Writer.Parameters(sps: [], pps: [], width: width, height: height), frames: [(data: Data, key: Bool)] = []
        for (n, s) in starts.enumerated() {
            var end = n + 1 < starts.count ? starts[n + 1] - 3 : b.count
            while b[end - 1] == 0 { end -= 1 }
            let unit = Array(b[s..<end])
            switch unit[0] & 31 {
            case 7: p.sps = unit
            case 8: p.pps = unit
            case 1, 5: frames.append((u32(UInt32(unit.count)) + Data(unit), unit[0] & 31 == 5)) // one slice per picture
            default: break
            }
        }
        return Clip(p: p, frames: frames)
    }

    static func main() throws {
        let args = CommandLine.arguments // page, 4K H.264, TV app, 1080p H.264, portrait H.264, 1080p JPEG, 4K JPEG
        let photo = try load(args[2], 3840, 2160), movie = try load(args[4], 1920, 1080), portrait = try load(args[5], 1216, 2160)
        let server = StreamServer(page: try Data(contentsOf: URL(fileURLWithPath: args[1])), code: "4821", maxBacklog: 16_000_000)
        let picture = try Data(contentsOf: URL(fileURLWithPath: args[6])), slow = try Data(contentsOf: URL(fileURLWithPath: args[7]))
        server.tvApp = try Data(contentsOf: URL(fileURLWithPath: args[3]))
        let lock = NSLock(); var restart = false
        server.onNeedsKeyFrame = { lock.lock(); restart = true; lock.unlock() }
        print("port", try server.start()); fflush(stdout)
        let mux = FMP4Writer(); var at = 0, phase = 0.0, playing = ""
        while true {
            Thread.sleep(forTimeInterval: 0.15) // as often as the Mac repeats a still picture
            guard server.viewerCount > 0 else { continue }
            lock.lock(); if restart { at = 0; restart = false }; lock.unlock()
            let play = (try? String(contentsOfFile: "build/play", encoding: .utf8)) ?? "" // what emulator.sh asks for
            let now = ProcessInfo.processInfo.systemUptime
            if play != playing {
                if play == "picture" { server.sendStill(picture, id: 7) } else if play == "both" { server.sendStill(picture, id: 20) } else if play == "late" { // a large zoomed photo just before the next photo, and once more after it
                    for (file, id, wait) in [(slow, 8, 0.5), (picture, 9, 12.0), (slow, 8, 0)] { server.sendStill(file, id: UInt32(id)); Thread.sleep(forTimeInterval: wait) }
                } else if playing == "both" || playing == "late" || playing == "picture" { server.showVideo(from: 0) }
                playing = play; at = 0
            }
            if play == "picture" || play == "late" { continue } // no video while a photo is up, except from older senders ("both")
            let clip = play == "video" ? movie : play == "portrait" ? portrait : photo
            let frame = clip.frames[at % clip.frames.count]; at += 1
            if frame.key { server.setVideo(clip.p) }
            server.sendVideo(mux.fragment(frame: frame.data, time: now, isKey: frame.key), isKey: frame.key)
            var pcm = Data()
            for _ in 0..<7200 { phase += 2 * .pi * 440 / 48000; let s = UInt16(bitPattern: Int16(sin(phase) * 9000)); for _ in 0..<2 { pcm += [UInt8(s & 255), UInt8(s >> 8)] } }
            server.sendAudio(pcm, rate: 48000, time: mux.streamTime(now) ?? 0)
        }
    }
}
