import AppKit
import ScreenCaptureKit

/// Captures what the person picks in the macOS sharing menu and feeds it to the TV.
@MainActor
final class Sharer: NSObject, ObservableObject {
    @Published private(set) var addresses: [String] = []
    @Published private(set) var isSharing = false
    @Published private(set) var status = "Starting…"
    @Published private(set) var needsPermission = false

    @Published private(set) var showingPhotos = false
    let photos = PhotoShow()

    /// The client file from Google Cloud, once it has been added.
    @Published private(set) var googleClient = UserDefaults.standard.data(forKey: "googleClient").flatMap { try? JSONDecoder().decode(GoogleClient.self, from: $0) }
    @Published private(set) var googleTask: Task<Void, Never>?
    private var google: GooglePhotos?

    /// Pictures first, or motion first. Changing it takes effect at once.
    @Published var sharpest = UserDefaults.standard.object(forKey: "sharpest") as? Bool ?? true {
        didSet {
            guard sharpest != oldValue else { return }
            UserDefaults.standard.set(sharpest, forKey: "sharpest")
            if !showingPhotos { feed?.video.setQuality(quality) }
            if isSharing, !showingPhotos, let filter { Task { await share(filter) } }
        }
    }
    private var quality: VideoPipeline.Quality { sharpest ? .sharp : .smooth }
    private var filter: SCContentFilter?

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
            let server = StreamServer(page: try Data(contentsOf: url), code: code, maxBacklog: 16_000_000)
            port = try server.start()
            feed = Feed(server: server, quality: quality)
        } catch {
            problem = "Could not start sharing on this network: \(error)"
        }
        GooglePhotos.emptyFolder() // in case the last run ended badly
        photos.show = { [weak self] picture in
            self?.feed?.video.capture(picture, orientation: .up, time: CMClockGetTime(CMClockGetHostTimeClock()))
        }
        let picker = SCContentSharingPicker.shared
        var options = SCContentSharingPickerConfiguration()
        options.allowedPickerModes = [.singleDisplay, .singleWindow, .singleApplication]
        picker.defaultConfiguration = options
        picker.add(self)
        picker.isActive = true
        refresh()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func choose() { problem = nil; needsPermission = false; SCContentSharingPicker.shared.present() }

    func stop(keepGoogle: Bool = false) {
        if !keepGoogle, let google { Task { await google.finish() } } // deletes the temporary copies
        let old = stream
        stream = nil
        feed?.pause()
        photos.clear(); showingPhotos = false
        setSharing(false)
        if let old { Task { try? await old.stopCapture() } }
    }

    /// Remembers the client file. Returns false if it is not one.
    func addGoogleClient(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), let client = GoogleClient(json: data) else { return false }
        googleClient = client; google = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(client), forKey: "googleClient")
        return true
    }

    func pickFromGoogle() {
        guard let googleClient, googleTask == nil else { return }
        stop(keepGoogle: true) // pick() clears the last selection itself
        let google = self.google ?? GooglePhotos(client: googleClient) { url in Task { @MainActor in NSWorkspace.shared.open(url) } }
        self.google = google
        problem = nil
        googleTask = Task {
            defer { googleTask = nil; refresh() }
            do {
                let ids = try await google.pick()
                if ids.isEmpty { problem = "No photos were picked." }
                showPhotos(ids.map { .google(google, $0) }, keepGoogle: true)
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch { problem = error.localizedDescription }
        }
        refresh()
    }

    func cancelGoogle() { googleTask?.cancel() }

    func showPhotos(_ sources: [PhotoShow.Source], keepGoogle: Bool = false) {
        guard !sources.isEmpty, let feed else { return }
        stop(keepGoogle: keepGoogle)
        problem = nil; needsPermission = false
        feed.video.setQuality(.sharp)
        feed.resume()
        showingPhotos = true
        photos.start(sources)
        setSharing(true)
    }

    private func share(_ filter: SCContentFilter) async {
        guard let feed else { return }
        self.filter = filter
        if let google { await google.finish() }
        if showingPhotos { photos.clear(); showingPhotos = false; feed.pause() }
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
            problem = nil; needsPermission = false
            setSharing(true)
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        stream = nil
        feed?.pause()
        let error = error as NSError
        if error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue {
            needsPermission = true
            problem = "macOS blocked screen recording. Turn on Wi-Fi Screen Share in the settings below, then quit and reopen this app."
        } else if error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userStopped.rawValue {
            problem = nil
        } else {
            problem = "Could not capture the screen: \(error.localizedDescription) (\(error.code))"
        }
        setSharing(false)
    }

    private func setSharing(_ on: Bool) {
        isSharing = on
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Sharing the screen")
        } else if !on, let token = awake {
            ProcessInfo.processInfo.endActivity(token); awake = nil
        }
        refresh()
    }

    private func refresh() {
        let now = localAddresses().map { "http://\($0):\(port)/\(code)" }
        if now != addresses { addresses = now }
        let tvs = feed?.server.viewerCount ?? 0
        let text: String
        if googleTask != nil { text = "Sign in and pick photos in your browser, then press Done there…" }
        else if let problem { text = problem }
        else if isSharing { text = tvs == 0 ? "Sharing. Waiting for a TV to open the address…" : "Showing on \(tvs) TV\(tvs == 1 ? "" : "s")\(feed?.video.sentSize.map { " at \($0.width) × \($0.height)" } ?? "")." }
        else { text = tvs == 0 ? "Not sharing." : "Your TV is connected. Choose what to show." }
        if text != status { status = text }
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

    init(server: StreamServer, quality: VideoPipeline.Quality) {
        self.server = server
        video = VideoPipeline(server: server, quality: quality)
        super.init()
        server.onNeedsKeyFrame = { [weak video] in video?.requestKeyFrame() }
    }

    func pause() { video.pause() }
    func resume() { video.resume() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: // unchanged screens arrive without a picture; the pipeline repeats the last one
            if let image = sampleBuffer.imageBuffer { video.capture(image, orientation: .up, time: sampleBuffer.presentationTimeStamp) }
        case .audio: server.sendAudio(sampleBuffer, timedBy: video)
        default: break
        }
    }
}

/// This Mac's addresses on Wi-Fi and Ethernet.
func localAddresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    var found: [String] = [], next = list
    while let entry = next?.pointee {
        next = entry.ifa_next
        guard String(cString: entry.ifa_name).hasPrefix("en"), entry.ifa_flags & UInt32(IFF_UP) != 0,
              let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
        var host = [CChar](repeating: 0, count: 64)
        if getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            let text = String(cString: host)
            if !text.hasPrefix("169.254.") { found.append(text) }
        }
    }
    return found
}
