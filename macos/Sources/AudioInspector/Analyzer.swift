import Foundation
import AVFoundation
import Accelerate
import CoreGraphics

enum Verdict {
    case genuine, standard, fakeHiRes, lossyTranscode, lossyFormat
    var title: String {
        switch self {
        case .genuine: return "看起來是真 Hi-Res"
        case .standard: return "規格正常"
        case .fakeHiRes: return "疑似假 Hi-Res"
        case .lossyTranscode: return "疑似有損來源轉檔"
        case .lossyFormat: return "有損格式"
        }
    }
    var icon: String {
        switch self {
        case .genuine: return "checkmark.seal.fill"
        case .standard: return "checkmark.circle.fill"
        case .fakeHiRes: return "exclamationmark.triangle.fill"
        case .lossyTranscode: return "exclamationmark.triangle.fill"
        case .lossyFormat: return "info.circle.fill"
        }
    }
}

struct AudioReport {
    var fileName: String
    var path: String
    var container: String
    var codec: String
    var sampleRate: Double
    var channels: Int
    var declaredBits: Int?
    var effectiveBits: Int?
    var duration: Double
    var fileSize: Int64
    var bitrateKbps: Double
    var peakDB: Double?
    var cutoffHz: Double?
    var cutoffSlopeDB: Double?
    var verdict: Verdict
    var findings: [String]
    var bandsDB: [Float]          // 256 bands, average spectrum
    var spectrogram: CGImage?
    var tags: [(String, String)] = []
    var tagSuspect: Bool = false
}

struct AnalyzeError: Error { var msg: String }

enum Analyzer {
    static let fftN = 8192
    static let bands = 256

    static func fourcc(_ v: UInt32) -> String {
        let b = [UInt8((v >> 24) & 255), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)]
        return String(bytes: b, encoding: .macOSRoman)?.trimmingCharacters(in: .whitespaces) ?? "?"
    }

    static func flacBits(url: URL) -> Int? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 64), d.count >= 26, d[0] == 0x66, d[1] == 0x4C else { return nil }
        // STREAMINFO: bytes 18..: 20 bits rate, 3 bits ch-1, 5 bits bps-1
        let b12 = Int(d[20]), b13 = Int(d[21])
        let bps = (((b12 & 1) << 4) | (b13 >> 4)) + 1
        return bps
    }

    static func flacTags(url: URL) -> [(String, String)] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        guard let mg = try? h.read(upToCount: 4), mg == Data("fLaC".utf8) else { return [] }
        while true {
            guard let hd = try? h.read(upToCount: 4), hd.count == 4 else { return [] }
            let last = hd[0] & 0x80 != 0, type = hd[0] & 0x7F
            let len = Int(hd[1]) << 16 | Int(hd[2]) << 8 | Int(hd[3])
            if type == 4 {
                guard len < 16_000_000, let d = try? h.read(upToCount: len), d.count == len else { return [] }
                let b = [UInt8](d)
                func u32(_ o: Int) -> Int { o + 4 <= b.count ? Int(b[o]) | Int(b[o+1]) << 8 | Int(b[o+2]) << 16 | Int(b[o+3]) << 24 : 0 }
                var o = 4 + u32(0)
                let n = u32(o); o += 4
                var out: [(String, String)] = []
                for _ in 0..<n {
                    let l = u32(o); o += 4
                    guard l >= 0, o + l <= b.count else { break }
                    let str = String(decoding: b[o..<(o + l)], as: UTF8.self); o += l
                    if let eq = str.firstIndex(of: "=") {
                        out.append((String(str[..<eq]).uppercased(), String(str[str.index(after: eq)...])))
                    }
                }
                return out
            }
            if last { return [] }
            try? h.seek(toOffset: h.offsetInFile + UInt64(len))
        }
    }

    static func readTags(url: URL) -> [(String, String)] {
        var raw: [(String, String)] = []
        if url.pathExtension.lowercased() == "flac" { raw = flacTags(url: url) }
        if raw.isEmpty {
            let asset = AVURLAsset(url: url)
            for it in asset.metadata + asset.commonMetadata {
                guard let v = it.stringValue ?? it.numberValue?.stringValue else { continue }
                var k = it.commonKey?.rawValue ?? ""
                if k.isEmpty, let id = it.identifier?.rawValue { k = id.components(separatedBy: "/").last ?? id }
                if k.isEmpty, let ks = it.key as? String { k = ks }
                raw.append((k.uppercased(), v))
            }
        }
        let map: [(String, [String])] = [
            ("曲名", ["TITLE", "TIT2", "©NAM", "NAM"]), ("演出者", ["ARTIST", "TPE1", "©ART", "ART"]),
            ("專輯", ["ALBUM", "TALB", "ALBUMNAME", "©ALB", "ALB"]), ("專輯演出者", ["ALBUMARTIST", "ALBUM ARTIST", "TPE2", "AART"]),
            ("音軌", ["TRACKNUMBER", "TRACK", "TRCK", "TRKN"]), ("碟號", ["DISCNUMBER", "DISC", "TPOS", "DISK"]),
            ("日期", ["DATE", "YEAR", "TDRC", "TYER", "CREATIONDATE", "©DAY", "DAY"]), ("類型", ["GENRE", "TCON", "TYPE", "©GEN"]),
            ("作曲", ["COMPOSER", "TCOM", "©WRT"])]
        var out: [(String, String)] = []
        for (label, keys) in map {
            if let hit = raw.first(where: { keys.contains($0.0) && !$0.1.isEmpty }) { out.append((label, hit.1)) }
        }
        return out
    }

    static func looksGarbled(_ s: String) -> Bool {
        if s.contains("\u{FFFD}") { return true }
        var run = 0
        for u in s.unicodeScalars {
            if (u.value >= 0x80 && u.value <= 0x9F) || u.value == 0xFFFD { return true }
            if u.value >= 0xA0 && u.value <= 0xFF { run += 1; if run >= 3 { return true } } else { run = 0 }
        }
        if s.contains("Ã") || s.contains("Â") || s.contains("â€") { return true }
        return false
    }

    static func analyze(url: URL) throws -> AudioReport {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let ext = url.pathExtension.uppercased()
        var flac: FLACDecoder? = nil
        var avFile: AVAudioFile? = nil
        var codec = "?"
        var lossy = false
        var declared: Int? = nil
        let sr: Double
        let ch: Int
        var length: Int64
        if ext == "FLAC", let d = FLACDecoder(url: url) {
            flac = d
            sr = d.sampleRate; ch = d.channels
            length = d.totalSamples > 0 ? d.totalSamples : size * 2 / Int64(max(1, ch * d.bps / 8))
            codec = "FLAC"; declared = d.bps
        } else {
            let file: AVAudioFile
            do { file = try AVAudioFile(forReading: url) } catch { throw AnalyzeError(msg: "無法讀取（不支援的格式？）：\(error.localizedDescription)") }
            avFile = file
            let asbd = file.fileFormat.streamDescription.pointee
            sr = file.processingFormat.sampleRate
            ch = Int(file.processingFormat.channelCount)
            length = file.length
            let fid = asbd.mFormatID
            codec = fourcc(fid)
            switch fid {
            case kAudioFormatLinearPCM: codec = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 ? "PCM Float" : "PCM"
            case kAudioFormatFLAC: codec = "FLAC"
            case kAudioFormatAppleLossless: codec = "ALAC"
            case kAudioFormatMPEGLayer3: codec = "MP3"; lossy = true
            case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: codec = "AAC"; lossy = true
            default: break
            }
            declared = asbd.mBitsPerChannel > 0 ? Int(asbd.mBitsPerChannel) : nil
            if fid == kAudioFormatFLAC { declared = flacBits(url: url) ?? declared }
            if fid == kAudioFormatAppleLossless {
                switch asbd.mFormatFlags { case 1: declared = 16; case 2: declared = 20; case 3: declared = 24; case 4: declared = 32; default: break }
            }
            if lossy { declared = nil }
        }
        guard length > 0 else { throw AnalyzeError(msg: "檔案沒有音訊資料") }
        let duration = Double(length) / sr

        let readLen = Int(min(Int64(16384), length))
        let count = max(1, min(240, Int(length / Int64(readLen))))
        var avBuf: AVAudioPCMBuffer? = nil
        if let f = avFile { avBuf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(readLen)) }
        func nextChunk() -> [[Float]]? {
            if let d = flac { return d.read(frames: readLen) }
            guard let f = avFile, let b = avBuf, let _ = b.floatChannelData else { return nil }
            b.frameLength = 0
            do { try f.read(into: b, frameCount: AVAudioFrameCount(readLen)) } catch { return nil }
            if b.frameLength == 0 { return nil }
            var out: [[Float]] = []
            for c in 0..<ch { out.append(Array(UnsafeBufferPointer(start: b.floatChannelData![c], count: Int(b.frameLength)))) }
            return out
        }

        let n = fftN, half = n / 2
        let log2n = vDSP_Length(log2(Double(n)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { throw AnalyzeError(msg: "FFT 初始化失敗") }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        // HANN_NORM scales sum to ~ N/2*... normalise manually instead
        vDSP_hann_window(&window, vDSP_Length(n), 0)

        var avgPower = [Double](repeating: 0, count: half)
        var used = 0
        var columns: [[Float]] = []
        var allCols: [[Float]] = []
        var orBits: Int32 = 0
        var peak: Float = 0
        var mix = [Float](repeating: 0, count: n)
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var mag2 = [Float](repeating: 0, count: half)
        let perBand = half / bands

        let totalChunks = Int((length + Int64(readLen) - 1) / Int64(readLen))
        let stride = max(1, totalChunks / count)
        var chunk = -1
        while true {
            chunk += 1
            guard let chunkData = nextChunk() else { break }
            if chunk % stride != 0 { continue }
            let fl = chunkData[0].count
            guard fl > 0 else { continue }
            for k in 0..<n { mix[k] = 0 }
            let m = min(fl, n)
            for c in 0..<ch {
                let p = chunkData[c]
                var pk: Float = 0
                vDSP_maxmgv(chunkData[c], 1, &pk, vDSP_Length(fl))
                peak = max(peak, pk)
                for k in 0..<fl {
                    let v = Int32((p[k] * 8388608).rounded())
                    orBits |= v
                }
                mix.withUnsafeMutableBufferPointer { mp in
                    vDSP_vadd(mp.baseAddress!, 1, chunkData[c], 1, mp.baseAddress!, 1, vDSP_Length(m))
                }
            }
            var inv = 1 / Float(ch)
            vDSP_vsmul(mix, 1, &inv, &mix, 1, vDSP_Length(n))
            var rms: Float = 0
            vDSP_rmsqv(mix, 1, &rms, vDSP_Length(n))
            vDSP_vmul(mix, 1, window, 1, &mix, 1, vDSP_Length(n))

            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    mix.withUnsafeBufferPointer { mb in
                        mb.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                            vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &mag2, 1, vDSP_Length(half))
                }
            }
            // normalise so 0 dBFS sine = 1.0 : amplitude = sqrt(mag2)/(N/2)
            var scale = 1 / Float((n / 2) * (n / 2))
            vDSP_vsmul(mag2, 1, &scale, &mag2, 1, vDSP_Length(half))
            mag2[0] = mag2[1]

            var col = [Float](repeating: 0, count: bands)
            for b in 0..<bands {
                var s: Float = 0
                for k in 0..<perBand { s += mag2[b * perBand + k] }
                col[b] = 10 * log10f(s / Float(perBand) + 1e-20)
            }
            allCols.append(col)
            if rms > 1e-4 {
                columns.append(col)
                for k in 0..<half { avgPower[k] += Double(mag2[k]) }
                used += 1
            }
        }
        if used == 0 {
            for _ in 0..<1 { }
            // silent track: fall back to all columns
            columns = allCols
        }
        if columns.isEmpty { throw AnalyzeError(msg: "無法取得音訊樣本") }

        // average spectrum per band (power mean)
        var bandsDB = [Float](repeating: -200, count: bands)
        let norm = Double(max(used, 1))
        for b in 0..<bands {
            var s = 0.0
            for k in 0..<perBand { s += avgPower[b * perBand + k] }
            bandsDB[b] = Float(10 * log10(s / Double(perBand) / norm + 1e-20))
        }

        // cutoff detection: look for a steep cliff (>= 25 dB within ~1 kHz) above 4 kHz
        let nyq = sr / 2
        let binHz = nyq / Double(bands)
        let w = max(3, Int((1000 / binHz).rounded()))
        var bestD: Float = 0, bestI = -1, climb = 0
        let iMin = max(w, Int(4000 / binHz))
        if iMin < bands - w - 1 {
            for i in iMin..<(bands - w - 1) {
                var hi: Float = 0, lo: Float = 0
                for k in 0..<w { hi += bandsDB[i - k]; lo += bandsDB[i + 1 + k] }
                let d = (hi - lo) / Float(w)
                if d >= 25 && bestI < 0 { bestI = i; bestD = d }          // lowest-frequency cliff
                else if bestI >= 0 && i == bestI + 1 + climb && d > bestD { bestI = i; bestD = d; climb += 1 }  // climb to local max
            }
        }
        let hasCliff = bestI >= 0 && bestD >= 25
        let fullBand = !hasCliff
        let cutoff = hasCliff ? Double(bestI + 1) * binHz : nyq
        let slope: Double? = hasCliff ? Double(bestD) : nil

        let effBits: Int?
        if let d = flac { effBits = d.orAll == 0 ? nil : max(1, d.bps - d.orAll.trailingZeroBitCount) }
        else { effBits = orBits == 0 ? nil : max(1, 24 - orBits.trailingZeroBitCount) }
        let peakDB: Double? = peak > 0 ? Double(20 * log10f(peak)) : nil
        let bitrate = Double(size) * 8 / duration / 1000

        // verdict
        var findings: [String] = []
        var verdict: Verdict = .standard
        let claimsHiRes = sr > 48000 || (declared ?? 0) >= 24
        var bad = false
        if lossy {
            verdict = .lossyFormat
            findings.append("\(codec) 為有損壓縮格式，不屬於 Hi-Res。")
            if let s = slope, cutoff < 21000 { _ = s }
            findings.append(String(format: "頻譜有效上限約 %.1f kHz。", cutoff / 1000))
        } else {
            let cutK = cutoff / 1000
            if sr > 48000 && cutoff < 23000 {
                bad = true
                findings.append(String(format: "取樣率 %.1f kHz，但頻譜在約 %.1f kHz 即截止 —— 與 44.1/48 kHz 來源（或 CD / 有損檔）升頻後的特徵相符。", sr / 1000, cutK))
            }
            if cutoff < 20800 && (slope ?? 0) > 18 {
                bad = true
                let guess = cutK < 17 ? "約 128 kbps MP3/AAC" : (cutK < 19.5 ? "約 192–256 kbps MP3/AAC" : "高碼率 MP3/AAC")
                findings.append(String(format: "約 %.1f kHz 處有陡峭的低通截止（斜率 %.0f dB），典型有損編碼特徵（\(guess)）。", cutK, slope ?? 0))
                if !(sr > 48000 && cutoff < 23000) { }
            }
            if let d = declared, d >= 24, let e = effBits, e <= 16 {
                bad = true
                findings.append("宣稱 \(d) bit，但實際只用到 \(e) bit（低位元全為 0）—— 16 bit 內容補零而成。")
            }
            if !bad {
                if claimsHiRes {
                    verdict = .genuine
                    findings.append(fullBand ? String(format: "頻譜延伸至接近 Nyquist（%.1f kHz），沒有人為截止。", nyq / 1000) : String(format: "頻譜延伸至約 %.1f kHz，超過 CD 頻寬，無明顯升頻截止。", cutK))
                    if let d = declared, d >= 24, let e = effBits { findings.append("實際使用位元深度約 \(e) bit。") }
                } else {
                    verdict = .standard
                    findings.append(String(format: "頻譜延伸至約 %.1f kHz，沒有異常截止。", cutK))
                }
            } else {
                verdict = (claimsHiRes && ((sr > 48000 && cutoff < 23000) || (declared ?? 0) >= 24 && (effBits ?? 24) <= 16)) ? .fakeHiRes : .lossyTranscode
            }
        }
        findings.append("※ 為頻譜啟發式判斷，僅供參考；本身頻寬有限的錄音（如老錄音）可能誤判。")

        let tags = readTags(url: url)
        // spectrogram image
        let img = makeSpectrogram(columns: allCols.count > 0 ? allCols : columns)

        return AudioReport(fileName: url.lastPathComponent, path: url.path, container: ext, codec: codec,
                           sampleRate: sr, channels: ch, declaredBits: declared, effectiveBits: effBits,
                           duration: duration, fileSize: size, bitrateKbps: bitrate, peakDB: peakDB,
                           cutoffHz: cutoff, cutoffSlopeDB: slope, verdict: verdict, findings: findings,
                           bandsDB: bandsDB, spectrogram: img, tags: tags, tagSuspect: tags.contains { looksGarbled($0.1) })
    }

    static let stops: [(Float, (Float, Float, Float))] = [
        (0.0, (0, 0, 0.02)), (0.2, (0.2, 0.03, 0.4)), (0.4, (0.55, 0.1, 0.4)),
        (0.6, (0.9, 0.3, 0.2)), (0.8, (0.99, 0.65, 0.1)), (1.0, (1, 1, 0.8))]

    static func color(_ t: Float) -> (UInt8, UInt8, UInt8) {
        let x = min(max(t, 0), 1)
        for i in 1..<stops.count where x <= stops[i].0 {
            let a = stops[i - 1], b = stops[i]
            let f = (x - a.0) / (b.0 - a.0)
            func mixc(_ p: Float, _ q: Float) -> UInt8 { UInt8(min(255, max(0, (p + (q - p) * f) * 255))) }
            return (mixc(a.1.0, b.1.0), mixc(a.1.1, b.1.1), mixc(a.1.2, b.1.2))
        }
        return (255, 255, 204)
    }

    static func makeSpectrogram(columns: [[Float]]) -> CGImage? {
        let w = columns.count, h = bands
        guard w > 0 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for x in 0..<w {
            for y in 0..<h {
                let db = columns[x][h - 1 - y]
                let (r, g, b) = color((db + 130) / 120)
                let o = (y * w + x) * 4
                px[o] = r; px[o + 1] = g; px[o + 2] = b; px[o + 3] = 255
            }
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let prov = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: prov,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
