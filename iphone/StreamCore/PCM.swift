import Foundation

/// iOS hands over app sound in several layouts. The TV page wants one: 16-bit little-endian stereo.
struct PCMLayout {
    var isFloat: Bool, isBigEndian: Bool, bits: Int, channels: Int, isInterleaved: Bool

    func stereo16(_ planes: [UnsafeRawBufferPointer]) -> Data? {
        guard channels > 0, let first = planes.first, isFloat ? bits == 32 : bits == 16 else { return nil }
        if !isInterleaved && planes.count < min(channels, 2) { return nil }
        let width = bits / 8, stride = isInterleaved ? width * channels : width
        let frames = first.count / stride
        func sample(_ frame: Int, _ channel: Int) -> Int16 {
            let plane = isInterleaved ? first : planes[channel]
            let at = frame * stride + (isInterleaved ? channel * width : 0)
            guard at + width <= plane.count else { return 0 }
            if isFloat {
                let raw = plane.loadUnaligned(fromByteOffset: at, as: UInt32.self)
                let f = Float(bitPattern: isBigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw))
                return f.isFinite ? Int16(max(-1, min(1, f)) * 32767) : 0
            }
            let raw = plane.loadUnaligned(fromByteOffset: at, as: UInt16.self)
            return Int16(bitPattern: isBigEndian ? UInt16(bigEndian: raw) : UInt16(littleEndian: raw))
        }
        var out = [Int16](); out.reserveCapacity(frames * 2)
        for i in 0..<frames {
            let left = sample(i, 0)
            out.append(left.littleEndian)
            out.append((channels > 1 ? sample(i, 1) : left).littleEndian)
        }
        return out.withUnsafeBytes { Data($0) }
    }
}
