import CoreMedia
import ImageIO
import ReplayKit

/// iOS runs this while the screen is being broadcast, even when the app itself is closed.
final class SampleHandler: RPBroadcastSampleHandler {
    private var server: StreamServer?
    private var video: VideoPipeline?
    private var heartbeat: DispatchSourceTimer?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let pageURL = Bundle.main.url(forResource: "tv", withExtension: "html"),
              let page = try? Data(contentsOf: pageURL) else {
            return stopWith("The TV page is missing from the app.")
        }
        let server = StreamServer(page: page, code: Shared.code)
        // As many pixels as iOS hands over. It often shrinks the screen before this sees it.
        let video = VideoPipeline(server: server, quality: .init(maxWidth: 3840, maxHeight: 2160, fps: 30, bitrate: 20_000_000))
        server.onNeedsKeyFrame = { [weak video] in video?.requestKeyFrame() }
        do {
            Shared.beat(viewers: 0) // tells the app to stay off the port
            Handover.ask()
            let port = try start(server)
            Shared.port = Int(port)
            UsualTV.open(port: port, server: server)
        } catch {
            Shared.clearBeat()
            return stopWith("Could not start sharing on this network (\(error)).")
        }
        self.server = server
        self.video = video

        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: 1)
        timer.setEventHandler { [weak server] in Shared.beat(viewers: server?.viewerCount ?? 0) }
        timer.resume()
        heartbeat = timer
    }

    /// Waits a moment for the app to give up the usual port.
    private func start(_ server: StreamServer) throws -> UInt16 {
        for _ in 0..<15 {
            if let port = try? server.start(first: Shared.usualPort, tries: 1) { return port }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return try server.start(first: Shared.usualPort)
    }

    override func broadcastFinished() {
        heartbeat?.cancel()
        video?.stop()
        server?.stop()
        Shared.clearBeat()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .video:
            guard let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let raw = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
            let orientation = raw.flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
            video?.capture(image, orientation: orientation, time: sampleBuffer.presentationTimeStamp)
        case .audioApp:
            if let video { server?.sendAudio(sampleBuffer, timedBy: video) }
        default:
            break // the microphone is never sent
        }
    }

    private func stopWith(_ message: String) {
        finishBroadcastWithError(NSError(domain: "ScreenToTV", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))
    }
}
