import Foundation
#if canImport(Darwin)
import Darwin
private let streamSocket = SOCK_STREAM
private let sendFlags: Int32 = 0
#else
import Glibc
private let streamSocket = Int32(SOCK_STREAM.rawValue)
private let sendFlags = Int32(MSG_NOSIGNAL)
#endif

/// A small web server that gives the TV its page and then the live stream.
///
/// `GET /` or `/1234` returns the page. `GET /app` returns the app for Android TVs, if there is one. `GET /stream?code=1234` never ends: it is a run of packets,
/// each one type byte, a 4-byte length, then the data.
final class StreamServer {
    enum Packet: UInt8 { case codec = 1, setup, video, audio, ping, still }
    struct SocketError: Error { let step: String, code: Int32 }

    private static let maxConnections = 24, maxViewers = 4

    private final class Viewer {
        let ready = NSCondition()
        var queue: [Data] = [], backlog = 0, needsKey = true, closed = false, maxHeight = 1080, width = 1920
    }

    private let pageVersion: String // so that a page left open on a TV can tell that the app has a newer one
    private let page: Data, code: String, maxBacklog: Int
    private let lock = NSLock()
    private var viewers: [ObjectIdentifier: Viewer] = [:]
    private var setup: [Data] = []
    private var kept: Data?, keptID: UInt32 = 0 // the picture that covers the video, for TVs that join later
    private var oldApps = 0, stopped = false
    private var connections = 0
    /// Wrong codes, counted for each address, so that nobody can lock out someone else's TV.
    private struct Guesses {
        var wrong = 0, locks = 0, until = Date.distantPast
        /// Every `limit` wrong codes lock for 30 seconds, then twice as long each time, up to 16 minutes.
        mutating func add(limit: Int) {
            wrong += 1
            guard wrong >= limit else { return }
            until = Date().addingTimeInterval(30 * Double(1 << min(locks, 5))); wrong = 0; locks += 1
        }
    }
    private var guesses: [UInt32: Guesses] = [:]
    private var allGuesses = Guesses() // of everyone together, against someone who keeps changing address
    private var known: Set<UInt32> = [] // addresses that have had the right code. `allGuesses` does not lock them out
    private var listener: Int32 = -1

    /// The Android TV app, for installing from this server. Set it before `start`.
    var tvApp: Data?
    /// A page that shows whether a TV treats video differently from pictures. Set it before starting.
    var colourCheck: Data?

    /// Called with what a TV reports about itself: how many milliseconds something took it.
    var onReport: ([String: Double]) -> Void = { _ in }

    /// Called when a TV needs a complete picture to start from.
    var onNeedsKeyFrame: () -> Void = {}

    /// `maxBacklog` is how many unsent bytes a slow TV may pile up before the stream skips ahead.
    init(page: Data, code: String, maxBacklog: Int = 4_000_000) {
        pageVersion = String(page.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }, radix: 16)
        self.page = page; self.code = code; self.maxBacklog = maxBacklog
    }

    /// The tallest picture that every connected TV says it can play.
    var viewerMaxHeight: Int { lock.lock(); defer { lock.unlock() }; return viewers.values.map(\.maxHeight).min() ?? 1080 }

    /// Whether a TV draws pages with more dots than 1920 across, so that a larger picture shows more.
    var drawsLarge: Bool { lock.lock(); defer { lock.unlock() }; return viewers.values.contains { $0.width > 1920 } }

    /// Whether a projector runs our app from before version 3, which cannot show photos as pictures. It shows a note to update it.
    var hasOldApp: Bool { lock.lock(); defer { lock.unlock() }; return oldApps > 0 }

    var viewerCount: Int { lock.lock(); defer { lock.unlock() }; return viewers.count }

    /// Starts on the first free port from `first` and returns it.
    func start(first: UInt16 = 8080, tries: UInt16 = 10) throws -> UInt16 {
        let fd = socket(AF_INET, streamSocket, 0)
        guard fd >= 0 else { throw SocketError(step: "socket", code: errno) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        for port in first..<(first + tries) {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = 0 // every interface
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0, listen(fd, 16) == 0 else { continue }
            listener = fd
            Thread.detachNewThread { [weak self] in
                while true {
                    let client = accept(fd, nil, nil)
                    if client < 0 {
                        if errno == EINTR || errno == ECONNABORTED { continue }
                        return
                    }
                    guard let self else { close(client); return }
                    self.admit(client)
                }
            }
            return port
        }
        let reason = errno
        close(fd)
        throw SocketError(step: "bind", code: reason)
    }

    func stop() {
        if listener >= 0 { shutdown(listener, Int32(SHUT_RDWR)); close(listener); listener = -1 }
        lock.lock(); stopped = true; let all = Array(viewers.values); lock.unlock()
        for v in all { v.ready.lock(); v.closed = true; v.ready.signal(); v.ready.unlock() }
    }

    // MARK: Sending

    /// Those that get video now: nobody while a picture is up. Hold `lock`.
    private func watching() -> [Viewer] { kept == nil ? Array(viewers.values) : [] }

    func setVideo(_ p: FMP4Writer.Parameters) {
        let packets = [Self.pack(.codec, Data(p.codec.utf8)), Self.pack(.setup, FMP4Writer.initSegment(p))]
        lock.lock(); setup = packets; lock.unlock()
    }

    func sendVideo(_ fragment: Data, isKey: Bool) {
        let packet = Self.pack(.video, fragment)
        lock.lock(); let all = watching(), setup = self.setup; lock.unlock()
        var askForKey = false
        for v in all {
            v.ready.lock()
            if v.backlog > maxBacklog { // Wi-Fi cannot keep up: skip ahead instead of falling behind
                v.queue.removeAll { $0.first != Packet.still.rawValue }; v.backlog = 0; v.needsKey = true; askForKey = !isKey
            }
            if isKey { v.needsKey = false; v.queue += setup }
            if !v.needsKey { v.queue.append(packet); v.backlog += packet.count; v.ready.signal() }
            v.ready.unlock()
        }
        if askForKey { onNeedsKeyFrame() }
    }

    func sendAudio(_ stereo16: Data, rate: Double, time: Double) {
        let packet = Self.pack(.audio, u64(time.bitPattern) + u32(UInt32(rate)) + stereo16)
        lock.lock(); let all = watching(); lock.unlock()
        for v in all {
            v.ready.lock()
            if !v.needsKey { v.queue.append(packet); v.backlog += packet.count; v.ready.signal() }
            v.ready.unlock()
        }
    }

    /// Shows a picture (a JPEG file) instead of video until `showVideo`. TVs show pictures truer than video, which they process, and
    /// some change the whole screen while one plays. So they get no video at all meanwhile. The picture overtakes whatever is
    /// waiting to be sent, and a better copy may follow under the same `id`.
    func sendStill(_ image: Data, id: UInt32) {
        let packet = Self.pack(.still, u32(id) + u64(Double.infinity.bitPattern) + image)
        lock.lock(); kept = packet; keptID = id; let all = Array(viewers.values); lock.unlock()
        for v in all {
            v.ready.lock()
            v.queue = [packet]; v.backlog = 0; v.needsKey = true; v.ready.signal() // only the latest counts
            v.ready.unlock()
        }
    }

    /// Back to video. TVs keep the picture up until it plays.
    func showVideo() {
        lock.lock()
        let all = kept == nil ? [] : Array(viewers.values)
        let packet = Self.pack(.still, u32(keptID) + u64(0)) // from whatever time the video starts
        kept = nil
        lock.unlock()
        guard !all.isEmpty else { return }
        for v in all { v.ready.lock(); v.queue.append(packet); v.needsKey = true; v.ready.signal(); v.ready.unlock() }
        onNeedsKeyFrame()
    }

    private static func pack(_ type: Packet, _ body: Data) -> Data { Data([type.rawValue]) + u32(UInt32(body.count)) + body }

    // MARK: Requests

    private func admit(_ fd: Int32) {
        lock.lock()
        let ok = connections < Self.maxConnections
        if ok { connections += 1 }
        lock.unlock()
        guard ok else { close(fd); return }
        var yes: Int32 = 1
        let int = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &yes, int)
        #if canImport(Darwin)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, int)
        #endif
        var wait = timeval(tv_sec: 8, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        Thread.detachNewThread { [weak self] in
            if let self {
                self.answer(fd)
                self.lock.lock(); self.connections -= 1; self.lock.unlock()
            }
            close(fd)
        }
    }

    private func answer(_ fd: Int32) {
        guard let (target, isAndroidApp) = readTarget(fd) else { return reply(fd, "400 Bad Request") }
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0])
        let fields = parts.count > 1 ? parts[1].split(separator: "&").map(String.init) : []
        if path == "/stream" { return stream(fd, fields, isAndroidApp) }
        if path == "/report" {
            let from = Self.address(fd); lock.lock(); let refusal = refusal(fields, from); lock.unlock()
            if let refusal { return reply(fd, refusal) }
            var report: [String: Double] = [:]
            for field in fields {
                let pair = field.split(separator: "=")
                if pair.count == 2, pair[0] != "code", let value = Double(pair[1]), value.isFinite { report[String(pair[0])] = value }
            }
            onReport(report)
            return reply(fd, "204 No Content")
        }
        if path == "/" || path.dropFirst().allSatisfy(\.isNumber) { return reply(fd, "200 OK", page) }
        if path == "/check", let colourCheck { return reply(fd, "200 OK", colourCheck) }
        if path == "/app", let tvApp {
            return reply(fd, "200 OK", tvApp, type: "application/vnd.android.package-archive\r\nContent-Disposition: attachment; filename=\"Castaway.apk\"")
        }
        reply(fd, "404 Not Found")
    }

    /// Why a request may not go on, if so. Hold `lock`.
    private func refusal(_ fields: [String], _ from: UInt32) -> String? {
        let now = Date()
        if now < guesses[from]?.until ?? .distantPast || !known.contains(from) && now < allGuesses.until { return "429 Too Many Requests" }
        if fields.contains("code=\(code)") { guesses[from] = nil; known.insert(from); return nil }
        guesses[from, default: Guesses()].add(limit: 5); allGuesses.add(limit: 50)
        return "403 Forbidden"
    }

    /// The IPv4 address at the other end.
    private static func address(_ fd: Int32) -> UInt32 {
        var peer = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &size) } }
        return peer.sin_addr.s_addr
    }

    private func stream(_ fd: Int32, _ fields: [String], _ isAndroidApp: Bool) {
        let viewer = Viewer(), key = ObjectIdentifier(viewer)
        if fields.contains("max=2160") { viewer.maxHeight = 2160 }
        if let width = fields.first(where: { $0.hasPrefix("px=") }).flatMap({ Int($0.dropFirst(3)) }) { viewer.width = width }
        let asksForPictures = fields.contains { $0.hasPrefix("px=") }, isOldApp = isAndroidApp && !asksForPictures
        let from = Self.address(fd)
        lock.lock()
        if let kept { viewer.queue = [kept] }
        var refusal = refusal(fields, from)
        if refusal == nil { if viewers.count + oldApps >= Self.maxViewers { refusal = "503 Service Unavailable" } else if isOldApp { oldApps += 1 } else { viewers[key] = viewer } }
        lock.unlock()
        if let refusal { return reply(fd, refusal) }
        defer { lock.lock(); if isOldApp { oldApps -= 1 } else { viewers[key] = nil }; lock.unlock() }

        guard write(fd, Data("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nCache-Control: no-store\r\nX-Page: \(pageVersion)\r\nConnection: close\r\n\r\n".utf8)) else { return }
        if isOldApp { return showNotice(fd) }
        onNeedsKeyFrame()
        // A page from before 0.19, still open on a TV, goes to the video 6 seconds after a picture came. Sending it again starts that over.
        let isOld = !asksForPictures
        var repeated = Date()
        while true {
            if isOld, Date().timeIntervalSince(repeated) > 3 {
                repeated = Date()
                lock.lock(); let picture = kept; lock.unlock()
                if let picture { guard write(fd, picture) else { return } }
            }
            viewer.ready.lock()
            if viewer.queue.isEmpty && !viewer.closed { _ = viewer.ready.wait(until: Date().addingTimeInterval(1)) }
            let batch = viewer.queue, closed = viewer.closed
            viewer.queue.removeAll(); viewer.backlog = 0
            viewer.ready.unlock()
            if closed { return }
            for packet in batch.isEmpty ? [Self.pack(.ping, Data())] : batch {
                guard write(fd, packet) else { return }
            }
        }
    }

    /// Tells someone with an old projector app to update it, in the only way that app can show. Always the same video frame.
    private func showNotice(_ fd: Int32) {
        let writer = FMP4Writer(), p = OldAppNotice.parameters
        guard write(fd, Self.pack(.codec, Data(p.codec.utf8)) + Self.pack(.setup, FMP4Writer.initSegment(p))) else { return }
        while true {
            lock.lock(); let isOver = stopped; lock.unlock()
            guard !isOver, write(fd, Self.pack(.video, writer.fragment(frame: OldAppNotice.frame, time: Date().timeIntervalSince1970, isKey: true))) else { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    private func readTarget(_ fd: Int32) -> (target: String, isAndroidApp: Bool)? {
        var head = Data(), chunk = [UInt8](repeating: 0, count: 2048)
        while head.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = recv(fd, &chunk, chunk.count, 0)
            guard n > 0, head.count + n <= 16_384 else { return nil }
            head.append(contentsOf: chunk[0..<n])
        }
        let line = String(decoding: head.prefix { $0 != 13 }, as: UTF8.self).split(separator: " ")
        let isAndroidApp = String(decoding: head, as: UTF8.self).lowercased().contains("\r\nuser-agent: dalvik") // how Android names its apps. No browser says that
        return line.count == 3 && line[0] == "GET" ? (String(line[1]), isAndroidApp) : nil
    }

    private func reply(_ fd: Int32, _ status: String, _ body: Data = Data(), type: String = "text/html; charset=utf-8") {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nX-Frame-Options: DENY\r\nConnection: close\r\n\r\n"
        _ = write(fd, Data(head.utf8) + body)
    }

    private func write(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = send(fd, raw.baseAddress! + sent, raw.count - sent, sendFlags)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
}
