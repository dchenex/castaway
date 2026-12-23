import AVFoundation
import MediaToolbox
import UniformTypeIdentifiers

/// What the browser says about the video that is open there.
struct Film: Codable, Sendable {
    var source: String, type: String, size: Int64
    var time: Double, playing: Bool, rate: Float, silent: Bool
}

/// Plays the same video as the browser, silently on this Mac, and hands its pictures and sound to the TV.
@MainActor
final class FilmPlayer {
    typealias Sound = (_ stereo16: Data, _ rate: Double, _ hostTime: Double) -> Void

    let bytes: FilmBytes
    private let source: String
    private let player: AVPlayer, item: AVPlayerItem
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
    ])
    private var timer: Timer?, orientation = CGImagePropertyOrientation.up
    private var film: Film, lastJump = Date.distantPast, lastWord = Date()
    private let ears: Ears

    init(_ film: Film, show: @escaping (CVPixelBuffer, CGImagePropertyOrientation) -> Void, sound: @escaping Sound) {
        self.film = film
        source = film.source
        bytes = FilmBytes(size: film.size, type: film.type)
        let asset = AVURLAsset(url: URL(string: "castaway://film/\(UUID().uuidString).mp4")!)
        asset.resourceLoader.setDelegate(bytes, queue: bytes.queue)
        item = AVPlayerItem(asset: asset)
        item.add(output)
        ears = Ears(item: item, sound: sound)
        player = AVPlayer(playerItem: item)
        player.preventsDisplaySleepDuringVideoPlayback = false
        Task { [weak self] in
            if let track = try? await asset.loadTracks(withMediaType: .video).first, let turn = try? await track.load(.preferredTransform) {
                switch Int((atan2(turn.b, turn.a) * 180 / .pi).rounded()) {
                case 90: self?.orientation = .right
                case -90: self?.orientation = .left
                case 180, -180: self?.orientation = .down
                default: break
                }
            }
            if let track = try? await asset.loadTracks(withMediaType: .audio).first, let self, let tap = self.ears.tap() {
                let listen = AVMutableAudioMixInputParameters(track: track), mix = AVMutableAudioMix()
                listen.audioTapProcessor = tap
                mix.inputParameters = [listen]
                self.item.audioMix = mix
            }
            self?.start()
        }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = self.output.itemTime(forHostTime: CACurrentMediaTime())
                if self.output.hasNewPixelBuffer(forItemTime: now), let picture = self.output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) {
                    show(picture, self.orientation)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func isSame(_ other: Film) -> Bool { other.source == source && other.size == bytes.size }

    private var ready = false
    private func start() { ready = true; jump(); follow(film) }

    /// Keeps in step with the browser.
    func follow(_ now: Film) {
        // Someone skipped, if the browser is not where it would have got to by itself.
        let expected = film.time + (film.playing ? Date().timeIntervalSince(lastWord) * Double(film.rate) : 0)
        let skipped = abs(now.time - expected) > 0.7
        film = now; lastWord = Date(); ears.silent = now.silent
        guard ready else { return }
        let behind = now.time - player.currentTime().seconds
        if !now.playing {
            if player.rate != 0 { player.pause() }
            if abs(behind) > 0.1 { jump() }
        } else {
            // A small difference does not matter, because only the TV has sound. Jumping costs a moment, so not too often.
            if skipped ? abs(behind) > 0.3 : abs(behind) > 1.5 && Date().timeIntervalSince(lastJump) > 4 { jump() }
            if player.rate != now.rate { player.playImmediately(atRate: now.rate) }
        }
    }

    private func jump() {
        lastJump = Date()
        player.seek(to: CMTime(seconds: film.time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        timer?.invalidate(); timer = nil
        ears.silent = true
        player.pause(); player.replaceCurrentItem(with: nil)
        bytes.close()
    }
}

/// Listens in on the player's sound, and keeps it off this Mac's speakers.
private final class Ears: @unchecked Sendable {
    private weak var item: AVPlayerItem?
    private let sound: FilmPlayer.Sound
    private var format = AudioStreamBasicDescription()
    var silent = false

    init(item: AVPlayerItem, sound: @escaping FilmPlayer.Sound) { self.item = item; self.sound = sound }

    func tap() -> MTAudioProcessingTap? {
        var calls = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { Unmanaged<Ears>.fromOpaque(MTAudioProcessingTapGetStorage($0)).release() },
            prepare: { tap, _, format in Unmanaged<Ears>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().format = format.pointee },
            unprepare: nil,
            process: { tap, frames, _, list, framesOut, flagsOut in
                var when = CMTimeRange()
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, &when, framesOut) == noErr else { return }
                Unmanaged<Ears>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().hear(UnsafeMutableAudioBufferListPointer(list), when)
            })
        var tap: MTAudioProcessingTap?
        MTAudioProcessingTapCreate(kCFAllocatorDefault, &calls, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return tap
    }

    private func hear(_ list: UnsafeMutableAudioBufferListPointer, _ when: CMTimeRange) {
        let flags = format.mFormatFlags
        let layout = PCMLayout(isFloat: flags & kAudioFormatFlagIsFloat != 0, isBigEndian: false, bits: Int(format.mBitsPerChannel),
                               channels: Int(format.mChannelsPerFrame), isInterleaved: flags & kAudioFormatFlagIsNonInterleaved == 0)
        if !silent, when.start.isNumeric, let clock = item?.timebase,
           let samples = layout.stereo16(list.map { UnsafeRawBufferPointer(start: $0.mData, count: Int($0.mDataByteSize)) }) {
            sound(samples, format.mSampleRate, CMSyncConvertTime(when.start, from: clock, to: CMClockGetHostTimeClock()).seconds)
        }
        for buffer in list { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
    }
}

/// Gives the player the pieces of the video it wants. The browser extension fetches them.
final class FilmBytes: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "film-bytes"), size: Int64
    private let type: String
    private static let piece: Int64 = 2_000_000
    private var requests: [AVAssetResourceLoadingRequest] = []
    private var asker: (id: Int, answer: CheckedContinuation<String, Never>)?
    private var asked: (request: AVAssetResourceLoadingRequest, from: Int64)?
    private var count = 0, closed = false

    init(size: Int64, type: String) { self.size = size; self.type = type }

    /// The next piece wanted, such as "0-1999999", or nothing after a few quiet seconds.
    func want() async -> String {
        await withCheckedContinuation { answer in
            queue.async {
                self.asker?.answer.resume(returning: "")
                self.asked = nil // whoever was asked before has given up
                self.count += 1
                let id = self.count
                self.asker = (id, answer)
                self.ask()
                self.queue.asyncAfter(deadline: .now() + 5) { if self.asker?.id == id { self.asker = nil; answer.resume(returning: "") } }
            }
        }
    }

    func deliver(_ data: Data, from: Int64) {
        queue.async {
            guard let asked = self.asked, asked.from == from, let wants = asked.request.dataRequest else { return }
            self.asked = nil
            guard !data.isEmpty, self.requests.contains(asked.request) else { return }
            wants.respond(with: data)
            if wants.currentOffset >= self.end(wants) { asked.request.finishLoading(); self.requests.removeAll { $0 == asked.request } }
        }
    }

    func close() {
        queue.async {
            self.closed = true
            for request in self.requests { request.finishLoading(with: CancellationError()) }
            self.requests = []; self.asked = nil
            self.asker?.answer.resume(returning: ""); self.asker = nil
        }
    }

    private func end(_ wants: AVAssetResourceLoadingDataRequest) -> Int64 {
        wants.requestsAllDataToEndOfResource ? size : min(size, wants.requestedOffset + Int64(wants.requestedLength))
    }

    private func ask() {
        guard let asker, let request = requests.last, let wants = request.dataRequest else { return } // the latest matters most
        self.asker = nil
        asked = (request, wants.currentOffset)
        asker.answer.resume(returning: "\(wants.currentOffset)-\(min(end(wants), wants.currentOffset + Self.piece) - 1)")
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !closed else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = (UTType(mimeType: type) ?? .mpeg4Movie).identifier
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard request.dataRequest != nil else { request.finishLoading(); return true }
        requests.append(request)
        ask()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        requests.removeAll { $0 == request }
        if asked?.request == request { asked = nil }
    }
}
