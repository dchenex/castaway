import Foundation

extension FMP4Writer.Parameters {
    /// What the video says about its own colours, for finding out why a TV shows them wrong. BT.709 in limited range is "1/1/1, limited".
    var colours: String {
        var bits = Bits(sps)
        bits.skip(8) // the kind of unit
        let profile = bits.read(8)
        bits.skip(16); _ = bits.number()
        if [100, 110, 122, 244, 44].contains(profile) {
            if bits.number() == 3 { bits.skip(1) }
            _ = bits.number(); _ = bits.number(); bits.skip(1)
            if bits.read(1) == 1 { return "own scaling, not read" }
        }
        _ = bits.number()
        let order = bits.number()
        if order == 0 { _ = bits.number() } else if order == 1 { return "odd order, not read" }
        _ = bits.number(); bits.skip(1); _ = bits.number(); _ = bits.number()
        if bits.read(1) == 0 { bits.skip(1) }
        bits.skip(1)
        if bits.read(1) == 1 { for _ in 0..<4 { _ = bits.number() } } // cropping
        guard bits.read(1) == 1 else { return "colours not said" }
        if bits.read(1) == 1, bits.read(8) == 255 { bits.skip(32) } // the shape of a dot
        if bits.read(1) == 1 { bits.skip(1) }
        guard bits.read(1) == 1 else { return "colours not said" }
        bits.skip(3)
        let range = bits.read(1) == 1 ? "full" : "limited"
        guard bits.read(1) == 1 else { return "colours not said, \(range)" }
        return "\(bits.read(8))/\(bits.read(8))/\(bits.read(8)), \(range)"
    }

    private struct Bits {
        private var bytes: [UInt8] = [], at = 0
        init(_ unit: [UInt8]) { // without the 3 that keeps two zeros from looking like the start of a unit
            var zeros = 0
            for b in unit {
                if b == 3, zeros >= 2 { zeros = 0; continue }
                bytes.append(b); zeros = b == 0 ? zeros + 1 : 0
            }
        }
        mutating func read(_ n: Int) -> Int {
            var value = 0
            for _ in 0..<n { value = value << 1 | (at / 8 < bytes.count ? Int(bytes[at / 8] >> (7 - at % 8)) & 1 : 0); at += 1 }
            return value
        }
        mutating func skip(_ n: Int) { at += n }
        mutating func number() -> Int { // as H.264 writes numbers of any size
            var zeros = 0
            while zeros < 24, at < bytes.count * 8, read(1) == 0 { zeros += 1 }
            return (1 << zeros) - 1 + read(zeros)
        }
    }
}
