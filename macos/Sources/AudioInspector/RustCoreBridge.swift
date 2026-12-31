import Foundation
import CoreGraphics

enum AppLanguage: String {
    case zh, en
}

enum TagWriteMode: String, CaseIterable, Identifiable {
    case newFile
    case overwrite
    var id: String { rawValue }
}

struct RepairCandidate: Identifiable, Hashable {
    let id = UUID()
    let encodingName: String
    let text: String
    let score: Int

    static func == (lhs: RepairCandidate, rhs: RepairCandidate) -> Bool {
        lhs.encodingName == rhs.encodingName && lhs.text == rhs.text && lhs.score == rhs.score
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(encodingName)
        hasher.combine(text)
        hasher.combine(score)
    }
}

struct TagEntry: Identifiable, Hashable {
    let id = UUID()
    let key: String
    let rawKey: String
    let value: String
    let isGarbled: Bool
    let candidates: [RepairCandidate]

    static func == (lhs: TagEntry, rhs: TagEntry) -> Bool {
        lhs.key == rhs.key && lhs.rawKey == rhs.rawKey && lhs.value == rhs.value
            && lhs.isGarbled == rhs.isGarbled && lhs.candidates == rhs.candidates
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(key); hasher.combine(rawKey); hasher.combine(value)
        hasher.combine(isGarbled); hasher.combine(candidates)
    }
}

enum Verdict {
    case genuine, standard, needsReview, fakeHiRes, lossyTranscode, lossyFormat

    static func fromCore(_ key: String) -> Verdict {
        switch key {
        case "genuine": return .genuine
        case "standard": return .standard
        case "needs_review": return .needsReview
        case "fake_hires": return .fakeHiRes
        case "lossy_transcode": return .lossyTranscode
        case "lossy_format": return .lossyFormat
        default: return .standard
        }
    }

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
    var bandsDB: [Float]
    var spectrogramCols: [[Float]]
    var spectrogram: CGImage?
    var tags: [(String, String)]
    var tagEntries: [TagEntry]
    var tagSuspect: Bool
    var canWriteTags: Bool
    var lossy: Bool
    var fullBand: Bool
    var gentleUpsample: Bool
    var limitedBandwidthVintage: Bool
    var ditherSuspect: Bool
    var ultrasonicDropDB: Double?
    var noiseFloorDB: Double?
}

enum AnalyzeErrorCode {
    case unsupportedFormat, noAudioData, fftInitFailed, noAudioSamples, unknown
}

struct AnalyzeError: Error {
    var code: AnalyzeErrorCode
    var detail: String
    var msg: String

    init(code: AnalyzeErrorCode = .unknown, detail: String = "") {
        self.code = code
        self.detail = detail
        self.msg = Self.format(code: code, detail: detail, lang: .zh)
    }

    static func format(code: AnalyzeErrorCode, detail: String, lang: AppLanguage) -> String {
        if !detail.isEmpty { return detail }
        switch code {
        case .unsupportedFormat:
            return lang == .en ? "Unable to read (unsupported format?)" : "無法讀取（不支援的格式？）"
        case .noAudioData:
            return lang == .en ? "File contains no audio data" : "檔案沒有音訊資料"
        case .fftInitFailed:
            return lang == .en ? "FFT initialization failed" : "FFT 初始化失敗"
        case .noAudioSamples:
            return lang == .en ? "Unable to decode audio samples" : "無法取得音訊樣本"
        case .unknown:
            return lang == .en ? "Analysis failed" : "分析失敗"
        }
    }
}

enum MetadataWriteError: LocalizedError {
    case coreFailed(String)
    var errorDescription: String? {
        switch self {
        case .coreFailed(let m): return m
        }
    }
}

// --- JSON DTOs returned by Rust Core ---

private struct CoreCandidateDTO: Decodable {
    let encoding: String
    let text: String
    let score: Int
}

private struct CoreTagEntryDTO: Decodable {
    let key: String
    let raw_key: String
    let value: String
    let is_garbled: Bool
    let candidates: [CoreCandidateDTO]
}

private struct CoreReportDTO: Decodable {
    let file_name: String
    let path: String
    let container: String
    let codec: String
    let sample_rate: Double
    let channels: Int
    let declared_bits: Int?
    let effective_bits: Int?
    let duration: Double
    let file_size: Int64
    let bitrate_kbps: Double
    let peak_db: Double?
    let cutoff_hz: Double
    let cutoff_slope_db: Double?
    let verdict: String
    let bands_db: [Float]
    let spectrogram_cols: [[Float]]
    let tag_entries: [CoreTagEntryDTO]
    let tag_suspect: Bool
    let can_write_tags: Bool
    let lossy: Bool
    let full_band: Bool
    let gentle_upsample: Bool
    let limited_bandwidth_vintage: Bool
    let dither_suspect: Bool
    let ultrasonic_drop_db: Double?
    let noise_floor_db: Double?
}

private struct CoreAnalyzeResponse: Decodable {
    let ok: Bool
    let report: CoreReportDTO?
    let error: String?
}

private struct CoreTagsResponse: Decodable {
    let ok: Bool
    let tag_entries: [CoreTagEntryDTO]?
    let error: String?
}

private struct CoreWriteResponse: Decodable {
    let ok: Bool
    let path: String?
    let error: String?
}

private func consumeCoreString(_ ptr: UnsafeMutablePointer<CChar>?) -> Data {
    guard let p = ptr else { return Data() }
    defer { ai_free_string(p) }
    return Data(String(cString: p).utf8)
}

private func mapTagDTOs(_ dtos: [CoreTagEntryDTO]) -> [TagEntry] {
    dtos.map { d in
        TagEntry(
            key: d.key,
            rawKey: d.raw_key,
            value: d.value,
            isGarbled: d.is_garbled,
            candidates: d.candidates.map {
                RepairCandidate(encodingName: $0.encoding, text: $0.text, score: $0.score)
            }
        )
    }
}

enum Analyzer {
    static let bands = 256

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
        let w = columns.count
        let h = columns.first?.count ?? bands
        guard w > 0, h > 0 else { return nil }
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

    static func looksGarbled(_ s: String) -> Bool {
        if s.contains("\u{FFFD}") { return true }
        var run = 0
        for u in s.unicodeScalars {
            if (u.value >= 0x80 && u.value <= 0x9F) || u.value == 0xFFFD { return true }
            if u.value >= 0xA0 && u.value <= 0xFF { run += 1; if run >= 3 { return true } } else { run = 0 }
        }
        return s.contains("Ã") || s.contains("Â") || s.contains("â€")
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

    static func analyze(url: URL) throws -> AudioReport {
        let data = url.path.withCString { consumeCoreString(ai_analyze_json($0)) }
        let decoded: CoreAnalyzeResponse
        do {
            decoded = try JSONDecoder().decode(CoreAnalyzeResponse.self, from: data)
        } catch {
            throw AnalyzeError(code: .unknown, detail: "Core decode error: \(error)")
        }
        guard decoded.ok, let d = decoded.report else {
            throw AnalyzeError(code: .unsupportedFormat, detail: decoded.error ?? "Analysis failed")
        }

        let tagEntries = mapTagDTOs(d.tag_entries)
        let img = makeSpectrogram(columns: d.spectrogram_cols)
        var report = AudioReport(
            fileName: d.file_name,
            path: d.path,
            container: d.container,
            codec: d.codec,
            sampleRate: d.sample_rate,
            channels: d.channels,
            declaredBits: d.declared_bits,
            effectiveBits: d.effective_bits,
            duration: d.duration,
            fileSize: d.file_size,
            bitrateKbps: d.bitrate_kbps,
            peakDB: d.peak_db,
            cutoffHz: d.cutoff_hz,
            cutoffSlopeDB: d.cutoff_slope_db,
            verdict: Verdict.fromCore(d.verdict),
            findings: [],
            bandsDB: d.bands_db,
            spectrogramCols: d.spectrogram_cols,
            spectrogram: img,
            tags: tagEntries.map { ($0.key, $0.value) },
            tagEntries: tagEntries,
            tagSuspect: d.tag_suspect,
            canWriteTags: d.can_write_tags,
            lossy: d.lossy,
            fullBand: d.full_band,
            gentleUpsample: d.gentle_upsample,
            limitedBandwidthVintage: d.limited_bandwidth_vintage,
            ditherSuspect: d.dither_suspect,
            ultrasonicDropDB: d.ultrasonic_drop_db,
            noiseFloorDB: d.noise_floor_db
        )
        report.findings = formatFindings(for: report, lang: .zh)
        return report
    }

    static func readTagEntries(url: URL) -> [TagEntry] {
        let data = url.path.withCString { consumeCoreString(ai_read_tags_json($0)) }
        guard let decoded = try? JSONDecoder().decode(CoreTagsResponse.self, from: data),
              decoded.ok, let list = decoded.tag_entries else {
            return []
        }
        return mapTagDTOs(list)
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
                findings.append(lang == .en
                    ? "Sample rate is \(srKStr) kHz, but the spectrum cuts off around \(cutKStr) kHz — consistent with upsampling from a 44.1/48 kHz (CD or lossy) source."
                    : "取樣率 \(srKStr) kHz，但頻譜在約 \(cutKStr) kHz 即截止 —— 與 44.1/48 kHz 來源（或 CD / 有損檔）升頻後的特徵相符。")
            }
            if cutoff < 20800 && (slope ?? 0) > 18 {
                bad = true
                let guess = lang == .en
                    ? (cutK < 17 ? "~128 kbps MP3/AAC" : (cutK < 19.5 ? "~192–256 kbps MP3/AAC" : "high-bitrate MP3/AAC"))
                    : (cutK < 17 ? "約 128 kbps MP3/AAC" : (cutK < 19.5 ? "約 192–256 kbps MP3/AAC" : "高碼率 MP3/AAC"))
                findings.append(lang == .en
                    ? "Steep low-pass cutoff around \(cutKStr) kHz (slope \(slopeStr) dB), typical of lossy encoding (\(guess))."
                    : "約 \(cutKStr) kHz 處有陡峭的低通截止（斜率 \(slopeStr) dB），典型有損編碼特徵（\(guess)）。")
            }
            if let d = declared, d >= 24, let e = effBits, e <= 16 {
                bad = true
                findings.append(lang == .en
                    ? "Declared \(d)-bit, but only \(e) bits are actually used (lower bits are all zero) — zero-padded 16-bit content."
                    : "宣稱 \(d) bit，但實際只用到 \(e) bit（低位元全為 0）—— 16 bit 內容補零而成。")
            }
            if r.gentleUpsample {
                bad = true
                let dropStr = r.ultrasonicDropDB.map { String(format: "%.0f", $0) } ?? "—"
                findings.append(lang == .en
                    ? "No steep brickwall cliff, but energy above 22.5 kHz drops by ~\(dropStr) dB compared to 15–20 kHz — consistent with gentle-filter upsampling."
                    : "雖無陡峭磚牆截止，但 22.5 kHz 以上能量較 15–20 kHz 劇降約 \(dropStr) dB —— 符合柔和濾波器升頻特徵。")
            }
            if r.ditherSuspect {
                let nfStr = r.noiseFloorDB.map { String(format: "%.1f", $0) } ?? "−96"
                findings.append(lang == .en
                    ? "Flat high-frequency noise floor near \(nfStr) dBFS (close to theoretical 16-bit dither level). Possible dithered 16-bit content saved as \(declared ?? 24)-bit."
                    : "偵測到接近 \(nfStr) dBFS 的平坦高頻底噪（接近 16-bit 理論 dither 水準），可能是 16-bit 加 dither 後存成 \(declared ?? 24)-bit。")
            }
            if r.limitedBandwidthVintage && !bad {
                findings.append(lang == .en
                    ? "High-frequency energy is naturally weak with no sharp artificial cutoff — likely a vintage or band-limited recording. Please verify with the spectrogram."
                    : "高頻能量本身偏弱但無明顯人為磚牆截止，可能是老錄音或頻寬本來就有限的素材，建議點擊頻譜圖人工確認。")
            }
            if !bad && !r.limitedBandwidthVintage && !r.ditherSuspect {
                if claimsHiRes {
                    if r.fullBand {
                        findings.append(lang == .en
                            ? "Spectrum extends near Nyquist (\(nyqKStr) kHz) with no artificial cutoff."
                            : "頻譜延伸至接近 Nyquist（\(nyqKStr) kHz），沒有人為截止。")
                    } else {
                        findings.append(lang == .en
                            ? "Spectrum extends to around \(cutKStr) kHz, beyond CD bandwidth, with no obvious upsampling cutoff."
                            : "頻譜延伸至約 \(cutKStr) kHz，超過 CD 頻寬，無明顯升頻截止。")
                    }
                    if let d = declared, d >= 24, let e = effBits {
                        findings.append(lang == .en
                            ? "Effective bit depth is approximately \(e) bit."
                            : "實際使用位元深度約 \(e) bit。")
                    }
                } else {
                    findings.append(lang == .en
                        ? "Spectrum extends to around \(cutKStr) kHz with no abnormal cutoff."
                        : "頻譜延伸至約 \(cutKStr) kHz，沒有異常截止。")
                }
            }
        }

        findings.append(lang == .en
            ? "Note: Heuristic spectral analysis for reference only; recordings with naturally limited bandwidth (e.g., vintage recordings) may trigger false positives."
            : "※ 為頻譜啟發式判斷，僅供參考；本身頻寬有限的錄音（如老錄音）可能誤判。")
        return findings
    }
}

private func writeTagsViaCore(url: URL, updates: [String: String], mode: TagWriteMode) throws -> URL {
    let jsonData = try JSONSerialization.data(withJSONObject: updates)
    guard let jsonStr = String(data: jsonData, encoding: .utf8) else {
        throw MetadataWriteError.coreFailed("Failed encoding tag updates")
    }
    let respData = url.path.withCString { pPtr in
        jsonStr.withCString { uPtr in
            consumeCoreString(ai_write_tags_json(pPtr, uPtr, mode == .overwrite))
        }
    }
    guard let resp = try? JSONDecoder().decode(CoreWriteResponse.self, from: respData),
          resp.ok, let outPath = resp.path else {
        let msg = (try? JSONDecoder().decode(CoreWriteResponse.self, from: respData))?.error ?? "Write failed"
        throw MetadataWriteError.coreFailed(msg)
    }
    return URL(fileURLWithPath: outPath)
}

enum FLACMetadataWriter {
    @discardableResult
    static func writeTags(url: URL, updates: [String: String], mode: TagWriteMode) throws -> URL {
        try writeTagsViaCore(url: url, updates: updates, mode: mode)
    }
}

enum ID3TagTool {
    @discardableResult
    static func writeTags(url: URL, updates: [String: String], mode: TagWriteMode) throws -> URL {
        try writeTagsViaCore(url: url, updates: updates, mode: mode)
    }
}
