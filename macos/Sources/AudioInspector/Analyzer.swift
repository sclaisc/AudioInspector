import Foundation
import AVFoundation
import Accelerate
import CoreGraphics

enum AppLanguage: String {
    case zh, en
}

enum Verdict {
    case genuine, standard, needsReview, fakeHiRes, lossyTranscode, lossyFormat
    func localizedTitle(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.genuine, .zh): return "看起來是真 Hi-Res"
        case (.genuine, .en): return "Likely Genuine Hi-Res"
        case (.standard, .zh): return "規格正常"
        case (.standard, .en): return "Normal Specs"
        case (.needsReview, .zh): return "待人工確認"
        case (.needsReview, .en): return "Needs Review"
        case (.fakeHiRes, .zh): return "疑似假 Hi-Res"
        case (.fakeHiRes, .en): return "Suspected Fake Hi-Res"
        case (.lossyTranscode, .zh): return "疑似有損來源轉檔"
        case (.lossyTranscode, .en): return "Suspected Lossy Transcode"
        case (.lossyFormat, .zh): return "有損格式"
        case (.lossyFormat, .en): return "Lossy Format"
        }
    }
    var title: String { localizedTitle(.zh) }
    var icon: String {
        switch self {
        case .genuine: return "checkmark.seal.fill"
        case .standard: return "checkmark.circle.fill"
        case .needsReview: return "questionmark.circle.fill"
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
    var spectrogramCols: [[Float]] = [] // time x 256 bands (dBFS) for hover readout & zoom
    var spectrogram: CGImage?
    var tags: [(String, String)] = []
    var tagEntries: [TagEntry] = []
    var tagSuspect: Bool = false
    var canWriteTags: Bool = false
    var lossy: Bool = false
    var fullBand: Bool = false
    var gentleUpsample: Bool = false
    var limitedBandwidthVintage: Bool = false
    var ditherSuspect: Bool = false
    var ultrasonicDropDB: Double? = nil
    var noiseFloorDB: Double? = nil
}

enum AnalyzeErrorCode {
    case unsupportedFormat, noAudioData, fftInitFailed, noAudioSamples, unknown
}

struct AnalyzeError: Error {
    var code: AnalyzeErrorCode = .unknown
    var detail: String = ""
    var msg: String

    init(msg: String, code: AnalyzeErrorCode = .unknown, detail: String = "") {
        self.code = code
        self.detail = detail
        self.msg = msg
    }

    init(code: AnalyzeErrorCode, detail: String = "") {
        self.code = code
        self.detail = detail
        self.msg = Self.format(code: code, detail: detail, lang: .zh)
    }

    static func format(code: AnalyzeErrorCode, detail: String, lang: AppLanguage) -> String {
        switch code {
        case .unsupportedFormat:
            return lang == .en
                ? "Unable to read (unsupported format?): \(detail)"
                : "無法讀取（不支援的格式？）：\(detail)"
        case .noAudioData:
            return lang == .en ? "File contains no audio data" : "檔案沒有音訊資料"
        case .fftInitFailed:
            return lang == .en ? "FFT initialization failed" : "FFT 初始化失敗"
        case .noAudioSamples:
            return lang == .en ? "Unable to decode audio samples" : "無法取得音訊樣本"
        case .unknown:
            return detail.isEmpty ? (lang == .en ? "Analysis failed" : "分析失敗") : detail
        }
    }
}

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

    static func readTagEntries(url: URL) -> [TagEntry] {
        let ext = url.pathExtension.lowercased()
        let map: [(String, [String])] = [
            ("title", ["TITLE", "TIT2", "©NAM", "NAM"]),
            ("artist", ["ARTIST", "TPE1", "©ART", "ART"]),
            ("album", ["ALBUM", "TALB", "ALBUMNAME", "©ALB", "ALB"]),
            ("album_artist", ["ALBUMARTIST", "ALBUM ARTIST", "TPE2", "AART"]),
            ("track", ["TRACKNUMBER", "TRACK", "TRCK", "TRKN"]),
            ("disc", ["DISCNUMBER", "DISC", "TPOS", "DISK"]),
            ("date", ["DATE", "YEAR", "TDRC", "TYER", "CREATIONDATE", "©DAY", "DAY"]),
            ("genre", ["GENRE", "TCON", "TYPE", "©GEN"]),
            ("composer", ["COMPOSER", "TCOM", "©WRT"]),
        ]

        struct RawItem {
            let rawKey: String
            let value: String
            let rawBytes: Data?
        }

        var raw: [RawItem] = []
        if ext == "flac" {
            raw = flacTags(url: url).map { RawItem(rawKey: $0.0, value: $0.1, rawBytes: nil) }
        } else if ext == "mp3" {
            raw = ID3TagTool.readRawTags(url: url).map {
                RawItem(rawKey: $0.frameID, value: $0.text, rawBytes: $0.rawBytes)
            }
        }
        if raw.isEmpty {
            let asset = AVURLAsset(url: url)
            for it in asset.metadata + asset.commonMetadata {
                guard let v = it.stringValue ?? it.numberValue?.stringValue else { continue }
                var k = it.commonKey?.rawValue ?? ""
                if k.isEmpty, let id = it.identifier?.rawValue { k = id.components(separatedBy: "/").last ?? id }
                if k.isEmpty, let ks = it.key as? String { k = ks }
                raw.append(RawItem(rawKey: k.uppercased(), value: v, rawBytes: nil))
            }
        }

        var out: [TagEntry] = []
        for (label, keys) in map {
            guard let hit = raw.first(where: { keys.contains($0.rawKey) && !$0.value.isEmpty }) else { continue }
            var candidates: [RepairCandidate] = []
            if let rb = hit.rawBytes {
                candidates = EncodingRepair.candidates(fromRawBytes: rb, originalText: hit.value)
            }
            if candidates.isEmpty && EncodingRepair.looksGarbled(hit.value) {
                candidates = EncodingRepair.candidates(fromMojibake: hit.value)
            }
            let garbled = EncodingRepair.looksGarbled(hit.value) || !candidates.isEmpty
            out.append(TagEntry(
                key: label,
                rawKey: hit.rawKey,
                value: hit.value,
                isGarbled: garbled,
                candidates: candidates
            ))
        }

        // Cross-field encoding consensus: when another field in the same file clearly prefers
        // an encoding (e.g. Shift-JIS kana in title or GB2312 L1 in title), boost that encoding
        // to break ties in short kanji-only fields (e.g. artist).
        var votes: [String: Int] = [:]
        for entry in out where entry.candidates.count >= 2 {
            let top = entry.candidates[0], second = entry.candidates[1]
            if top.score > second.score {
                votes[top.encodingName, default: 0] += (top.score - second.score)
            }
        }
        if let dominant = votes.max(by: { $0.value < $1.value })?.key {
            out = out.map { entry in
                guard entry.candidates.count >= 2 else { return entry }
                let reordered = entry.candidates.sorted { a, b in
                    let sa = a.score + (a.encodingName == dominant ? 2 : 0)
                    let sb = b.score + (b.encodingName == dominant ? 2 : 0)
                    return sa > sb
                }
                return TagEntry(key: entry.key, rawKey: entry.rawKey, value: entry.value,
                                isGarbled: entry.isGarbled, candidates: reordered)
            }
        }
        return out
    }

    static func readTags(url: URL) -> [(String, String)] {
        readTagEntries(url: url).map { ($0.key, $0.value) }
    }

    static func tagLabel(_ key: String, lang: AppLanguage) -> String {
        switch (key, lang) {
        case ("title", .zh): return "曲名"
        case ("title", .en): return "Title"
        case ("artist", .zh): return "演出者"
        case ("artist", .en): return "Artist"
        case ("album", .zh): return "專輯"
        case ("album", .en): return "Album"
        case ("album_artist", .zh): return "專輯演出者"
        case ("album_artist", .en): return "Album Artist"
        case ("track", .zh): return "音軌"
        case ("track", .en): return "Track"
        case ("disc", .zh): return "碟號"
        case ("disc", .en): return "Disc"
        case ("date", .zh): return "日期"
        case ("date", .en): return "Date"
        case ("genre", .zh): return "類型"
        case ("genre", .en): return "Genre"
        case ("composer", .zh): return "作曲"
        case ("composer", .en): return "Composer"
        default: return key
        }
    }

    static func formatFindings(for r: AudioReport, lang: AppLanguage) -> [String] {
        let codec = r.codec
        let sr = r.sampleRate
        let nyq = sr / 2
        let declared = r.declaredBits
        let effBits = r.effectiveBits
        let cutoff = r.cutoffHz ?? nyq
        let slope = r.cutoffSlopeDB
        let isLossy = r.lossy || r.verdict == .lossyFormat
        let claimsHiRes = sr > 48000 || (declared ?? 0) >= 24

        let cutK = cutoff / 1000
        let cutKStr = String(format: "%.1f", cutK)
        let srKStr = String(format: "%.1f", sr / 1000)
        let nyqKStr = String(format: "%.1f", nyq / 1000)
        let slopeStr = String(format: "%.0f", slope ?? 0)

        var findings: [String] = []
        var bad = false

        if isLossy {
            if lang == .en {
                findings.append("\(codec) is a lossy compressed format and not Hi-Res.")
                findings.append("Effective frequency ceiling is around \(cutKStr) kHz.")
            } else {
                findings.append("\(codec) 為有損壓縮格式，不屬於 Hi-Res。")
                findings.append("頻譜有效上限約 \(cutKStr) kHz。")
            }
        } else {
            if sr > 48000 && cutoff < 23000 {
                bad = true
                if lang == .en {
                    findings.append("Sample rate is \(srKStr) kHz, but the spectrum cuts off around \(cutKStr) kHz — consistent with upsampling from a 44.1/48 kHz (CD or lossy) source.")
                } else {
                    findings.append("取樣率 \(srKStr) kHz，但頻譜在約 \(cutKStr) kHz 即截止 —— 與 44.1/48 kHz 來源（或 CD / 有損檔）升頻後的特徵相符。")
                }
            }
            if cutoff < 20800 && (slope ?? 0) > 18 {
                bad = true
                if lang == .en {
                    let guess = cutK < 17 ? "~128 kbps MP3/AAC" : (cutK < 19.5 ? "~192–256 kbps MP3/AAC" : "high-bitrate MP3/AAC")
                    findings.append("Steep low-pass cutoff around \(cutKStr) kHz (slope \(slopeStr) dB), typical of lossy encoding (\(guess)).")
                } else {
                    let guess = cutK < 17 ? "約 128 kbps MP3/AAC" : (cutK < 19.5 ? "約 192–256 kbps MP3/AAC" : "高碼率 MP3/AAC")
                    findings.append("約 \(cutKStr) kHz 處有陡峭的低通截止（斜率 \(slopeStr) dB），典型有損編碼特徵（\(guess)）。")
                }
            }
            if let d = declared, d >= 24, let e = effBits, e <= 16 {
                bad = true
                if lang == .en {
                    findings.append("Declared \(d)-bit, but only \(e) bits are actually used (lower bits are all zero) — zero-padded 16-bit content.")
                } else {
                    findings.append("宣稱 \(d) bit，但實際只用到 \(e) bit（低位元全為 0）—— 16 bit 內容補零而成。")
                }
            }
            if r.gentleUpsample {
                bad = true
                let dropStr = r.ultrasonicDropDB.map { String(format: "%.0f", $0) } ?? "—"
                if lang == .en {
                    findings.append("No steep brickwall cliff, but energy above 22.5 kHz drops by ~\(dropStr) dB compared to 15–20 kHz — consistent with gentle-filter upsampling.")
                } else {
                    findings.append("雖無陡峭磚牆截止，但 22.5 kHz 以上能量較 15–20 kHz 劇降約 \(dropStr) dB —— 符合柔和濾波器升頻特徵。")
                }
            }
            if r.ditherSuspect {
                let nfStr = r.noiseFloorDB.map { String(format: "%.1f", $0) } ?? "−96"
                if lang == .en {
                    findings.append("Flat high-frequency noise floor near \(nfStr) dBFS (close to theoretical 16-bit dither level). Possible dithered 16-bit content saved as \(declared ?? 24)-bit.")
                } else {
                    findings.append("偵測到接近 \(nfStr) dBFS 的平坦高頻底噪（接近 16-bit 理論 dither 水準），可能是 16-bit 加 dither 後存成 \(declared ?? 24)-bit。")
                }
            }
            if r.limitedBandwidthVintage && !bad {
                if lang == .en {
                    findings.append("High-frequency energy is naturally weak with no sharp artificial cutoff — likely a vintage or band-limited recording. Please verify with the spectrogram.")
                } else {
                    findings.append("高頻能量本身偏弱但無明顯人為磚牆截止，可能是老錄音或頻寬本來就有限的素材，建議點擊頻譜圖人工確認。")
                }
            }
            if !bad && !r.limitedBandwidthVintage && !r.ditherSuspect {
                if claimsHiRes {
                    if r.fullBand {
                        if lang == .en {
                            findings.append("Spectrum extends near Nyquist (\(nyqKStr) kHz) with no artificial cutoff.")
                        } else {
                            findings.append("頻譜延伸至接近 Nyquist（\(nyqKStr) kHz），沒有人為截止。")
                        }
                    } else {
                        if lang == .en {
                            findings.append("Spectrum extends to around \(cutKStr) kHz, beyond CD bandwidth, with no obvious upsampling cutoff.")
                        } else {
                            findings.append("頻譜延伸至約 \(cutKStr) kHz，超過 CD 頻寬，無明顯升頻截止。")
                        }
                    }
                    if let d = declared, d >= 24, let e = effBits {
                        if lang == .en {
                            findings.append("Effective bit depth is approximately \(e) bit.")
                        } else {
                            findings.append("實際使用位元深度約 \(e) bit。")
                        }
                    }
                } else {
                    if lang == .en {
                        findings.append("Spectrum extends to around \(cutKStr) kHz with no abnormal cutoff.")
                    } else {
                        findings.append("頻譜延伸至約 \(cutKStr) kHz，沒有異常截止。")
                    }
                }
            }
        }

        if lang == .en {
            findings.append("Note: Heuristic spectral analysis for reference only; recordings with naturally limited bandwidth (e.g., vintage recordings) may trigger false positives.")
        } else {
            findings.append("※ 為頻譜啟發式判斷，僅供參考；本身頻寬有限的錄音（如老錄音）可能誤判。")
        }
        return findings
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
            do { file = try AVAudioFile(forReading: url) } catch { throw AnalyzeError(code: .unsupportedFormat, detail: error.localizedDescription) }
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
        guard length > 0 else { throw AnalyzeError(code: .noAudioData) }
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
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { throw AnalyzeError(code: .fftInitFailed) }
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
        if columns.isEmpty { throw AnalyzeError(code: .noAudioSamples) }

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

        // Additional heuristic: gentle-filter upsampling & vintage band-limited detection
        var gentleUpsample = false
        var limitedVintage = false
        var ultrasonicDropDB: Double? = nil
        if !lossy && sr > 48000 {
            func meanDB(fromHz loHz: Double, toHz hiHz: Double) -> Double? {
                let i0 = max(0, min(bands - 1, Int(loHz / binHz)))
                let i1 = max(i0, min(bands - 1, Int(hiHz / binHz)))
                guard i1 >= i0 else { return nil }
                var sum = 0.0
                for i in i0...i1 { sum += Double(bandsDB[i]) }
                return sum / Double(i1 - i0 + 1)
            }
            if let aud = meanDB(fromHz: 15000, toHz: 20000),
               let ultra = meanDB(fromHz: 22500, toHz: min(nyq, 44000)) {
                let drop = aud - ultra
                ultrasonicDropDB = drop
                if !hasCliff {
                    if ultra < -105 && drop > 35 && aud > -85 {
                        gentleUpsample = true
                    } else if ultra < -100 && aud <= -85 {
                        limitedVintage = true
                    }
                }
            }
        }

        // Additional heuristic: flat noise floor matching 16-bit TPDF dither saved as 24-bit.
        // In an 8192-pt Hann-windowed FFT, -96 dBFS broadband white noise sits near -126..-130 dBFS per bin.
        var ditherSuspect = false
        var noiseFloorDB: Double? = nil
        if !lossy, let d = declared, d >= 24, let e = effBits, e > 16 {
            let startB = max(0, Int(Double(bands) * 0.85))
            let tail = Array(bandsDB[startB..<bands]).map { Double($0) }
            if !tail.isEmpty {
                let mean = tail.reduce(0, +) / Double(tail.count)
                let variance = tail.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(tail.count)
                let stdDev = sqrt(variance)
                // Report approximate broadband equivalent floor (~ +36 dB for N/2=4096 bins)
                noiseFloorDB = mean + 10.0 * log10(Double(half))
                if mean > -130.5 && mean < -122.0 && stdDev < 1.8 && (sr <= 48000 || (ultrasonicDropDB ?? 0) < 15) {
                    ditherSuspect = true
                }
            }
        }

        // verdict
        var verdict: Verdict = .standard
        let claimsHiRes = sr > 48000 || (declared ?? 0) >= 24
        var bad = false
        if lossy {
            verdict = .lossyFormat
        } else {
            if sr > 48000 && cutoff < 23000 {
                bad = true
            }
            if cutoff < 20800 && (slope ?? 0) > 18 {
                bad = true
            }
            if gentleUpsample {
                bad = true
            }
            if let d = declared, d >= 24, let e = effBits, e <= 16 {
                bad = true
            }
            if !bad {
                if limitedVintage || ditherSuspect {
                    verdict = .needsReview
                } else {
                    verdict = claimsHiRes ? .genuine : .standard
                }
            } else {
                verdict = (claimsHiRes && ((sr > 48000 && cutoff < 23000) || gentleUpsample || ((declared ?? 0) >= 24 && (effBits ?? 24) <= 16))) ? .fakeHiRes : .lossyTranscode
            }
        }

        let tagEntries = readTagEntries(url: url)
        let tags = tagEntries.map { ($0.key, $0.value) }
        let extLower = url.pathExtension.lowercased()
        let canWriteTags = (extLower == "flac" || extLower == "mp3")
        // spectrogram image
        let specCols = allCols.count > 0 ? allCols : columns
        let img = makeSpectrogram(columns: specCols)

        var report = AudioReport(fileName: url.lastPathComponent, path: url.path, container: ext, codec: codec,
                                 sampleRate: sr, channels: ch, declaredBits: declared, effectiveBits: effBits,
                                 duration: duration, fileSize: size, bitrateKbps: bitrate, peakDB: peakDB,
                                 cutoffHz: cutoff, cutoffSlopeDB: slope, verdict: verdict, findings: [],
                                 bandsDB: bandsDB, spectrogramCols: specCols, spectrogram: img,
                                 tags: tags, tagEntries: tagEntries,
                                 tagSuspect: tagEntries.contains { $0.isGarbled },
                                 canWriteTags: canWriteTags, lossy: lossy, fullBand: fullBand,
                                 gentleUpsample: gentleUpsample, limitedBandwidthVintage: limitedVintage,
                                 ditherSuspect: ditherSuspect, ultrasonicDropDB: ultrasonicDropDB,
                                 noiseFloorDB: noiseFloorDB)
        report.findings = formatFindings(for: report, lang: .zh)
        return report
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
