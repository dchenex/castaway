import CoreAudio
import CoreMedia
import Foundation

extension StreamServer {
    /// Sends a block of system sound, lined up with the picture.
    func sendAudio(_ sampleBuffer: CMSampleBuffer, timedBy video: VideoPipeline) {
        guard viewerCount > 0, CMSampleBufferDataIsReady(sampleBuffer),
              let time = video.streamTime(sampleBuffer.presentationTimeStamp.seconds),
              let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM else { return }
        let flags = format.mFormatFlags
        let layout = PCMLayout(isFloat: flags & kAudioFormatFlagIsFloat != 0,
                               isBigEndian: flags & kAudioFormatFlagIsBigEndian != 0,
                               bits: Int(format.mBitsPerChannel),
                               channels: Int(format.mChannelsPerFrame),
                               isInterleaved: flags & kAudioFormatFlagIsNonInterleaved == 0)
        let samples = try? sampleBuffer.withAudioBufferList { list, _ in
            layout.stereo16(list.map { UnsafeRawBufferPointer(start: $0.mData, count: Int($0.mDataByteSize)) })
        }
        if let samples { sendAudio(samples, rate: format.mSampleRate, time: time) }
    }
}
