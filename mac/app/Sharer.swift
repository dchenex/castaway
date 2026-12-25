import AppKit
import ScreenCaptureKit

/// Captures what the person picks in the macOS sharing menu and feeds it to the TV.
@MainActor
final class Sharer: NSObject, ObservableObject {
    @Published private(set) var addresses: [String] = []
    @Published private(set) var isSharing = false
    @Published private(set) var status = "Starting…"
    /// Whether a TV shows something from this Mac right now, and if not, why.
    enum Stage { case live, ready, noTV, off, problem }
    @Published private(set) var stage = Stage.off {
        didSet { if stage != oldValue { NSApp?.dockTile.badgeLabel = stage == .live ? "TV" : nil } }
    }
    @Published private(set) var needsPermission = false

    @Published private(set) var isFollowing = false
    let photos = PhotoFollower(), tvs = TVs()

    /// When off, the TV is silent and the Mac plays its sound as usual. Changing it takes effect at once.
    @Published var sendsSound = UserDefaults.standard.object(forKey: "sendsSound") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sendsSound, forKey: "sendsSound"); feed?.sendsSound = sendsSound }
    }
    private let quality = VideoPipeline.Quality.sharp

    private var feed: Feed?
    private var stream: SCStream?
    private var port: UInt16 = 0
    private var code = ""
    private var problem: String?
    private var awake: NSObjectProtocol?

    override init() {
        super.init()
        let defaults = UserDefaults.standard
        code = defaults.string(forKey: "code") ?? String(Int.random(in: 1000...9999))
        defaults.set(code, forKey: "code")
        do {
            guard let url = Bundle.main.url(forResource: "tv", withExtension: "html") else { throw CocoaError(.fileNoSuchFile) }
            let page = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "'your device'", with: "'your Mac'")
            let server = StreamServer(page: Data(page.utf8), code: code, maxBacklog: 16_000_000)
            server.tvApp = Bundle.main.url(forResource: "projector", withExtension: "apk").flatMap { try? Data(contentsOf: $0) }
            server.colourCheck = Bundle.main.url(forResource: "check", withExtension: "html").flatMap { try? Data(contentsOf: $0) }
            port = try Self.start(server)
            feed = Feed(server: server, quality: quality)
            feed?.sendsSound = sendsSound
        } catch {
            problem = "Could not start sharing on this network: \(error)"
        }
        UserDefaults.standard.removeObject(forKey: "googleClient") // left by version 0.6
        UserDefaults.standard.removeObject(forKey: "sharpest") // and by 0.15
        BrowserExtension.refresh()
        photos.show = { [weak self] picture, orientation in
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            self?.feed?.resume()
            self?.feed?.video.capture(picture, orientation: orientation, time: time)
        }
        // Photos never become video: the TV gets them as JPEG files, and the encoder rests.
        photos.still = { [weak self] id, copy in self?.feed?.server.sendStill(copy, id: id); self?.feed?.pause() }
        photos.uncover = { [weak self] in self?.feed?.server.showVideo() }
        photos.drawsLarge = { [weak self] in self?.feed?.server.drawsLarge == true }
        feed?.server.onReport = { [weak self] report in Task { @MainActor in self?.photos.report(report) } }
        photos.prepare = { [weak self] film in self?.feed?.video.setQuality(film ? .smooth : .sharp) }
        photos.playsOnTV = { [weak self] in self?.sendsSound == true && (self?.feed?.server.viewerCount ?? 0) > 0 }
        if let feed {
            photos.sound = { [feed, video = feed.video, server = feed.server] samples, rate, time in
                if feed.sendsSound, server.viewerCount > 0, let time = video.streamTime(time) { server.sendAudio(samples, rate: rate, time: time) }
            }
        }
        let picker = SCContentSharingPicker.shared
        var options = SCContentSharingPickerConfiguration()
        options.allowedPickerModes = [.singleDisplay, .singleWindow, .singleApplication]
        picker.defaultConfiguration = options
        picker.add(self)
        picker.isActive = true
        tvs.start()
        follow()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.photos.check(); self?.refresh() }
        }
    }

    /// Uses the same port every time, so an address saved on a TV keeps working.
    private static func start(_ server: StreamServer) throws -> UInt16 {
        let usual = UInt16(exactly: UserDefaults.standard.integer(forKey: "port")).flatMap { $0 == 0 ? nil : $0 } ?? 8080
        for _ in 0..<10 { // the previous copy of the app may still be closing
            if let port = try? server.start(first: usual, tries: 1) { return port }
            Thread.sleep(forTimeInterval: 0.3)
        }
        let port = try server.start(first: usual)
        if UserDefaults.standard.object(forKey: "port") == nil { UserDefaults.standard.set(Int(port), forKey: "port") }
        return port
    }

    /// Opens the sharing page on a TV.
    func checkColours(on tv: TVs.TV) { if feed != nil { tvs.send(tv, path: ":\(port)/check", opened: "The colour check is on the TV. OK on its remote shows the next one. Send to TV brings Castaway back.") } }
    func send(to tv: TVs.TV) { if feed != nil { tvs.send(tv, path: ":\(port)/\(code)") } }

    func choose() { problem = nil; needsPermission = false; SCContentSharingPicker.shared.present() }

    func stop() {
        let old = stream
        stream = nil
        feed?.pause()
        photos.stop(); isFollowing = false
        photos.blacken()
        setSharing(false)
        if let old { Task { try? await old.stopCapture() } }
    }

    /// Makes the TV black until another photo is opened.
    func clearTV() { photos.clearTV(); refresh() }

    /// Sends only the photo that is open in the browser. Nothing else on the Mac reaches the TV.
    func follow() {
        guard let feed, !isFollowing else { return }
        stop()
        problem = nil; needsPermission = false
        feed.video.setQuality(.sharp)
        feed.resume()
        isFollowing = true
        photos.start()
        refresh()
    }

    private func share(_ filter: SCContentFilter) async {
        guard let feed else { return }
        if isFollowing { photos.stop(); isFollowing = false; feed.pause() }
        if let old = stream { stream = nil; try? await old.stopCapture() }
        feed.video.setQuality(quality)
        let size = filter.contentRect.size, pixels = CGFloat(filter.pointPixelScale)
        let scale = min(1, CGFloat(quality.maxWidth) / (size.width * pixels), CGFloat(quality.maxHeight) / (size.height * pixels))
        let settings = SCStreamConfiguration()
        settings.width = max(2, Int(size.width * pixels * scale) & ~1)
        settings.height = max(2, Int(size.height * pixels * scale) & ~1)
        settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        settings.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(quality.fps))
        settings.captureResolution = .best
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        settings.queueDepth = 6
        settings.capturesAudio = true
        settings.sampleRate = 48000
        settings.channelCount = 2
        settings.excludesCurrentProcessAudio = true
        let new = SCStream(filter: filter, configuration: settings, delegate: self)
        do {
            try new.addStreamOutput(feed, type: .screen, sampleHandlerQueue: feed.videoQueue)
            try new.addStreamOutput(feed, type: .audio, sampleHandlerQueue: feed.audioQueue)
            feed.resume()
            stream = new
            try await new.startCapture()
            feed.server.showVideo()
            problem = nil; needsPermission = false
            setSharing(true)
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        let old = stream
        stream = nil
        feed?.pause()
        if !isFollowing { photos.blacken() } // sharing also ends from the macOS menu or with the window; its last picture must not stay up
        if let old { Task { try? await old.stopCapture() } }
        let error = error as NSError
        if error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue {
            needsPermission = true
            problem = "macOS blocked screen recording. Turn on Castaway in the settings below, then quit and reopen this app."
        } else if error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userStopped.rawValue {
            problem = nil
        } else {
            problem = "Could not capture the screen: \(error.localizedDescription) (\(error.code))"
        }
        setSharing(false)
    }

    private func setSharing(_ on: Bool) {
        isSharing = on
        refresh()
    }

    private func keepAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Sharing the screen")
        } else if !on, let token = awake {
            ProcessInfo.processInfo.endActivity(token); awake = nil
        }
    }

    private func refresh() {
        let now = localAddresses().map { "http://\($0):\(port)/\(code)" }
        if now != addresses { addresses = now }
        let tvs = feed?.server.viewerCount ?? 0
        let text: String
        if let problem = problem ?? photos.problem { text = problem }
        else if tvs == 0, feed?.server.hasOldApp == true { text = "Your projector needs the new Castaway app. Install it again there, as shown under Projector, Chromecast or Google TV." }
        else if isFollowing {
            text = tvs == 0 ? "Send Castaway to your TV below, or open the address there."
                : photos.isFilm ? "Playing this video on \(tvs) TV\(tvs == 1 ? "" : "s")."
                : photos.isRow ? "Showing small photos on \(tvs) TV\(tvs == 1 ? "" : "s") while you browse."
                : photos.isKept && photos.photo != nil ? "The last photo stays on \(tvs == 1 ? "your TV" : "\(tvs) TVs") until you open another."
                : photos.photo != nil ? "Showing this photo on \(tvs) TV\(tvs == 1 ? "" : "s")." : "Your TV is black. Open a photo or video in Google Photos."
        }
        else if isSharing { text = tvs == 0 ? "Your screen is ready to show. Send Castaway to your TV below, or open the address there." : "Showing on \(tvs) TV\(tvs == 1 ? "" : "s")\(feed?.video.sentSize.map { " at \($0.width) × \($0.height)" } ?? "")." }
        else { text = tvs == 0 ? "Choose what to show below." : "Your TV is connected. Choose what to show." }
        if text != status { status = text }
        let shows = isSharing || isFollowing && (photos.isFilm || photos.photo != nil)
        let current: Stage = (problem ?? photos.problem) != nil ? .problem : !isSharing && !isFollowing ? .off : tvs == 0 ? .noTV : shows ? .live : .ready
        if current != stage { stage = current }
        keepAwake(isSharing || photos.photo != nil && (!photos.isKept || photos.isLinked) || photos.isFilm) // not for a photo someone forgot about
    }
}

extension Sharer: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in await self.share(filter) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {}
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.fail(error) }
    }
}

extension Sharer: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in if stream === self.stream { self.fail(error) } }
    }
}

/// Receives pictures and sound on background queues.
final class Feed: NSObject, SCStreamOutput {
    let server: StreamServer
    let videoQueue = DispatchQueue(label: "capture.video"), audioQueue = DispatchQueue(label: "capture.audio")
    let video: VideoPipeline
    var sendsSound = true

    init(server: StreamServer, quality: VideoPipeline.Quality) {
        self.server = server
        video = VideoPipeline(server: server, quality: quality, framed: true)
        super.init()
        server.onNeedsKeyFrame = { [weak video] in video?.requestKeyFrame() }
    }

    func pause() { video.pause() }
    func resume() { video.resume() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: // unchanged screens arrive without a picture; the pipeline repeats the last one
            if let image = sampleBuffer.imageBuffer { video.capture(image, orientation: .up, time: sampleBuffer.presentationTimeStamp) }
        case .audio: if sendsSound { server.sendAudio(sampleBuffer, timedBy: video) }
        default: break
        }
    }
}
