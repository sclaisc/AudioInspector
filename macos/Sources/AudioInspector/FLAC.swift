import Foundation
import Darwin

/// Minimal pure-Swift FLAC decoder (sequential, no CRC check). Supports up to 32-bit samples,
/// which Apple's AudioToolbox FLAC decoder cannot read.
final class FLACDecoder {
    let sampleRate: Double
    let channels: Int
    let bps: Int
    let totalSamples: Int64
    var orAll: Int64 = 0

    private var base: UnsafePointer<UInt8>
    private let size: Int
    private var mapLen: Int
    private var bitPos = 0
    private var overrun = false
    private var chBuf: [UnsafeMutablePointer<Int>] = []
    private var pending: [[Float]]
    private var finished = false

    init?(url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 42 else { close(fd); return nil }
        let len = Int(st.st_size)
        guard let m = mmap(nil, len, PROT_READ, MAP_PRIVATE, fd, 0), m != MAP_FAILED else { close(fd); return nil }
        close(fd)
        base = UnsafePointer(m.assumingMemoryBound(to: UInt8.self))
        size = len; mapLen = len
        var p = 0
        func fail() -> Bool { return false }
        if base[0] == 0x49, base[1] == 0x44, base[2] == 0x33, len > 10 {   // ID3v2
            p = 10 + (Int(base[6] & 0x7F) << 21 | Int(base[7] & 0x7F) << 14 | Int(base[8] & 0x7F) << 7 | Int(base[9] & 0x7F))
        }
        guard p + 4 < len, base[p] == 0x66, base[p+1] == 0x4C, base[p+2] == 0x61, base[p+3] == 0x43 else { munmap(m, len); return nil }
        p += 4
        var sr = 0, ch = 0, bp = 0; var total: Int64 = 0
        var got = false
        while p + 4 <= len {
            let hdr = base[p]
            let last = hdr & 0x80 != 0, type = hdr & 0x7F
            let l = Int(base[p+1]) << 16 | Int(base[p+2]) << 8 | Int(base[p+3])
            p += 4
            if type == 0 && l >= 34 && p + 34 <= len {
                var v: UInt64 = 0
                for i in 0..<8 { v = v << 8 | UInt64(base[p + 10 + i]) }
                sr = Int(v >> 44); ch = Int((v >> 41) & 7) + 1; bp = Int((v >> 36) & 31) + 1
                total = Int64(v & 0xFFFFFFFFF); got = true
            }
            p += l
            if last { break }
        }
        guard got, sr > 0, p < len else { munmap(m, len); return nil }
        sampleRate = Double(sr); channels = ch; bps = bp; totalSamples = total
        bitPos = p * 8
        pending = [[Float]](repeating: [], count: ch)
        for _ in 0..<(ch + 1) { chBuf.append(UnsafeMutablePointer<Int>.allocate(capacity: 65536 + 64)) }
    }

    deinit {
        munmap(UnsafeMutableRawPointer(mutating: base), mapLen)
        for b in chBuf { b.deallocate() }
    }

    // MARK: bit reader
    @inline(__always) private func peek64() -> UInt64 {
        let byte = bitPos >> 3
        var w: UInt64 = 0
        if byte + 8 <= size {
            w = UInt64(bigEndian: UnsafeRawPointer(base + byte).loadUnaligned(as: UInt64.self))
        } else {
            for i in 0..<8 { w = w << 8 | (byte + i < size ? UInt64(base[byte + i]) : 0) }
        }
        return w << UInt64(bitPos & 7)
    }
    @inline(__always) private func bits(_ n: Int) -> Int {
        if n == 0 { return 0 }
        let v = Int(peek64() >> UInt64(64 - n))
        bitPos += n
        if bitPos > size * 8 { overrun = true }
        return v
    }
    @inline(__always) private func signed(_ n: Int) -> Int {
        if n == 0 { return 0 }
        let v = bits(n)
        return (v << (64 - n)) >> (64 - n)
    }
    @inline(__always) private func unary() -> Int {
        var count = 0
        while true {
            let w = peek64()
            let avail = 64 - (bitPos & 7)
            let lz = w.leadingZeroBitCount
            if lz < avail { bitPos += lz + 1; return count + lz }
            count += avail; bitPos += avail
            if bitPos > size * 8 { overrun = true; return count }
        }
    }

    // MARK: decoding
    private func residual(_ buf: UnsafeMutablePointer<Int>, order: Int, n: Int) -> Bool {
        let method = bits(2)
        if method > 1 { return false }
        let pbits = method == 0 ? 4 : 5, esc = method == 0 ? 15 : 31
        let porder = bits(4), parts = 1 << porder
        let ps = n >> porder
        if ps < order || (n & (parts - 1)) != 0 { return false }
        var i = order
        for p in 0..<parts {
            let cnt = p == 0 ? ps - order : ps
            let param = bits(pbits)
            if param == esc {
                let nb = bits(5)
                for _ in 0..<cnt { buf[i] = signed(nb); i += 1 }
            } else {
                for _ in 0..<cnt {
                    let q = unary()
                    let r = param > 0 ? bits(param) : 0
                    let v = (q << param) | r
                    buf[i] = (v >> 1) ^ -(v & 1); i += 1
                }
            }
            if overrun { return false }
        }
        return true
    }

    private func subframe(_ buf: UnsafeMutablePointer<Int>, n: Int, bps: Int) -> Bool {
        if bits(1) != 0 { return false }
        let type = bits(6)
        var wasted = 0
        if bits(1) == 1 { wasted = unary() + 1 }
        let sb = bps - wasted
        if sb <= 0 || sb > 33 { return false }
        if type == 0 {
            let c = signed(sb)
            for i in 0..<n { buf[i] = c }
        } else if type == 1 {
            for i in 0..<n { buf[i] = signed(sb) }
        } else if type >= 8 && type <= 12 {
            let order = type - 8
            if order > n { return false }
            for i in 0..<order { buf[i] = signed(sb) }
            if !residual(buf, order: order, n: n) { return false }
            switch order {
            case 1: for i in 1..<max(n, 1) { buf[i] += buf[i-1] }
            case 2: for i in 2..<max(n, 2) { buf[i] += 2 * buf[i-1] - buf[i-2] }
            case 3: for i in 3..<max(n, 3) { buf[i] += 3 * buf[i-1] - 3 * buf[i-2] + buf[i-3] }
            case 4: for i in 4..<max(n, 4) { buf[i] += 4 * buf[i-1] - 6 * buf[i-2] + 4 * buf[i-3] - buf[i-4] }
            default: break
            }
        } else if type >= 32 {
            let order = (type & 31) + 1
            if order > n { return false }
            for i in 0..<order { buf[i] = signed(sb) }
            let prec = bits(4) + 1
            if prec == 16 { return false }
            var shift = signed(5); if shift < 0 { shift = 0 }
            var coef = [Int](repeating: 0, count: order)
            for j in 0..<order { coef[j] = signed(prec) }
            if !residual(buf, order: order, n: n) { return false }
            coef.withUnsafeBufferPointer { cp in
                for i in order..<max(n, order) {
                    var s = 0
                    for j in 0..<order { s += cp[j] * buf[i - 1 - j] }
                    buf[i] += s >> shift
                }
            }
        } else { return false }
        if wasted > 0 { for i in 0..<n { buf[i] <<= wasted } }
        return !overrun
    }

    private func decodeFrame() -> Bool {
        bitPos = (bitPos + 7) & ~7
        if bitPos / 8 + 6 > size { return false }
        if bits(14) != 0x3FFE { return false }
        _ = bits(2)
        let bsCode = bits(4), srCode = bits(4), chAssign = bits(4), ssCode = bits(3)
        _ = bits(1)
        let b0 = bits(8)
        if b0 >= 0xC0 { var extra = 0; var m = 0x40; while b0 & m != 0 { extra += 1; m >>= 1 }; _ = bits(8 * extra) }
        var n = 0
        switch bsCode {
        case 1: n = 192
        case 2...5: n = 576 << (bsCode - 2)
        case 6: n = bits(8) + 1
        case 7: n = bits(16) + 1
        case 8...15: n = 256 << (bsCode - 8)
        default: return false
        }
        if srCode == 12 { _ = bits(8) } else if srCode == 13 || srCode == 14 { _ = bits(16) }
        _ = bits(8)
        var fb = bps
        switch ssCode { case 1: fb = 8; case 2: fb = 12; case 4: fb = 16; case 5: fb = 20; case 6: fb = 24; case 7: fb = 32; default: break }
        let nch = chAssign < 8 ? chAssign + 1 : 2
        if nch != channels || n > 65536 { return false }
        for c in 0..<nch {
            var sb = fb
            if (chAssign == 8 && c == 1) || (chAssign == 9 && c == 0) || (chAssign == 10 && c == 1) { sb += 1 }
            if !subframe(chBuf[c], n: n, bps: sb) { return false }
        }
        bitPos = (bitPos + 7) & ~7
        bitPos += 16
        if chAssign == 8 { for i in 0..<n { chBuf[1][i] = chBuf[0][i] - chBuf[1][i] } }
        else if chAssign == 9 { for i in 0..<n { chBuf[0][i] += chBuf[1][i] } }
        else if chAssign == 10 {
            for i in 0..<n {
                let side = chBuf[1][i]
                let mid = (chBuf[0][i] << 1) | (side & 1)
                chBuf[0][i] = (mid + side) >> 1
                chBuf[1][i] = (mid - side) >> 1
            }
        }
        let scale = Float(1.0 / pow(2.0, Double(fb - 1)))
        var orv = 0
        for c in 0..<nch {
            let b = chBuf[c]
            var arr = [Float](repeating: 0, count: n)
            for i in 0..<n { let v = b[i]; orv |= v; arr[i] = Float(v) * scale }
            pending[c].append(contentsOf: arr)
        }
        orAll |= Int64(orv)
        return true
    }

    /// Returns up to `frames` frames, one Float array per channel; nil at end.
    func read(frames: Int) -> [[Float]]? {
        while pending[0].count < frames && !finished {
            if !decodeFrame() { finished = true }
        }
        let have = pending[0].count
        if have == 0 { return nil }
        let k = min(frames, have)
        var out: [[Float]] = []
        for c in 0..<channels {
            out.append(Array(pending[c][0..<k]))
            pending[c].removeFirst(k)
        }
        return out
    }
}
