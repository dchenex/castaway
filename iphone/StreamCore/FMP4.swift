import Foundation

/// Wraps H.264 frames in fragmented MP4, the only live format every TV browser's video player accepts.
/// Each frame becomes its own fragment so it can be shown the moment it arrives.
final class FMP4Writer {
    static let timescale: Double = 90_000
    private var sequence: UInt32 = 0
    private var origin: Double?
    private var lastEnd: UInt64 = 0

    struct Parameters: Equatable {
        var sps: [UInt8], pps: [UInt8], width: Int, height: Int
        var codec: String { "avc1." + sps[1...3].map { String(format: "%02x", $0) }.joined() }
    }

    /// Converts a capture time into stream time, so sound lines up with the picture.
    func streamTime(_ seconds: Double) -> Double? { origin.map { seconds - $0 } }

    /// A frame is given the span since the previous frame. That keeps the timeline free of
    /// gaps without waiting for the next frame to learn how long this one lasts.
    func fragment(frame: Data, time: Double, isKey: Bool) -> Data {
        if origin == nil { origin = time - 1.0 / 30 }
        let end = max(UInt64(max(0, (time - origin!) * Self.timescale)), lastEnd + 1)
        // After a long pause (nobody was watching) jump ahead instead of stretching one frame.
        let start = Double(end - lastEnd) > Self.timescale ? end - 3000 : lastEnd
        lastEnd = end
        sequence += 1

        let flags: UInt32 = isKey ? 0x0200_0000 : 0x0101_0000
        func moof(dataOffset: UInt32) -> Data {
            box("moof",
                full("mfhd", 0, 0, u32(sequence)),
                box("traf",
                    full("tfhd", 0, 0x020000, u32(1)),
                    full("tfdt", 1, 0, u64(start)),
                    full("trun", 0, 0x000701, u32(1), u32(dataOffset),
                         u32(UInt32(end - start)), u32(UInt32(frame.count)), u32(flags))))
        }
        let size = UInt32(moof(dataOffset: 0).count)
        return moof(dataOffset: size + 8) + box("mdat", frame)
    }

    static func initSegment(_ p: Parameters) -> Data {
        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].map { u32(UInt32($0)) }.reduce(Data(), +)
        let w = UInt16(p.width), h = UInt16(p.height)
        let avcC = box("avcC", Data([1, p.sps[1], p.sps[2], p.sps[3], 0xFF, 0xE1]),
                       u16(UInt16(p.sps.count)), Data(p.sps), Data([1]), u16(UInt16(p.pps.count)), Data(p.pps),
                       [100, 110, 122, 144].contains(p.sps[1]) ? Data([0xFD, 0xF8, 0xF8, 0]) : Data())
        let avc1 = box("avc1", Data(count: 6), u16(1), Data(count: 16), u16(w), u16(h),
                       u32(0x0048_0000), u32(0x0048_0000), u32(0), u16(1), Data(count: 32), u16(0x18), u16(0xFFFF), avcC,
                       box("colr", Data("nclx".utf8), u16(1), u16(1), u16(1), Data([0]))) // BT.709, limited range, so that no TV has to guess
        let stbl = box("stbl", full("stsd", 0, 0, u32(1), avc1), full("stts", 0, 0, u32(0)), full("stsc", 0, 0, u32(0)),
                       full("stsz", 0, 0, u32(0), u32(0)), full("stco", 0, 0, u32(0)))
        let minf = box("minf", full("vmhd", 0, 1, Data(count: 8)),
                       box("dinf", full("dref", 0, 0, u32(1), full("url ", 0, 1))), stbl)
        let mdia = box("mdia", full("mdhd", 0, 0, u32(0), u32(0), u32(UInt32(timescale)), u32(0), u16(0x55C4), u16(0)),
                       full("hdlr", 0, 0, u32(0), Data("vide".utf8), Data(count: 12), Data("Video\0".utf8)), minf)
        let tkhd = full("tkhd", 0, 3, u32(0), u32(0), u32(1), u32(0), u32(0), Data(count: 8), Data(count: 8), matrix,
                        u32(UInt32(w) << 16), u32(UInt32(h) << 16))
        let mvhd = full("mvhd", 0, 0, u32(0), u32(0), u32(UInt32(timescale)), u32(0), u32(0x10000), u16(0x0100),
                        Data(count: 10), matrix, Data(count: 24), u32(2))
        let mvex = box("mvex", full("trex", 0, 0, u32(1), u32(1), u32(0), u32(0), u32(0)))
        return box("ftyp", Data("isom".utf8), u32(0x200), Data("isomiso5avc1mp41".utf8))
            + box("moov", mvhd, box("trak", tkhd, mdia), mvex)
    }
}

func u16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
func u32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
func u64(_ v: UInt64) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }

private func box(_ type: String, _ parts: Data...) -> Data { box(type, parts) }
private func box(_ type: String, _ parts: [Data]) -> Data {
    var out = u32(UInt32(8 + parts.reduce(0) { $0 + $1.count }))
    out.append(Data(type.utf8))
    for p in parts { out.append(p) }
    return out
}
private func full(_ type: String, _ version: UInt8, _ flags: UInt32, _ parts: Data...) -> Data {
    box(type, [u32(UInt32(version) << 24 | flags)] + parts)
}
