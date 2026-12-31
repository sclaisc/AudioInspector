import Foundation
import CoreFoundation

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
    let key: String           // normalized key: "title", "artist", ...
    let rawKey: String        // original container key: "TITLE", "TIT2", ...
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

enum EncodingRepair {
    private static let cfEncodings: [(String, CFStringEncodings)] = [
        ("Big5", .big5_HKSCS_1999),
        ("GBK", .GB_18030_2000),
        ("Shift-JIS", .dosJapanese),
        ("EUC-KR", .EUC_KR),
    ]

    private static func nsEncoding(_ cf: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
    }

    static func decode(_ data: Data, encodingName: String) -> String? {
        if encodingName == "UTF-8" {
            return String(data: data, encoding: .utf8)
        }
        if let pair = cfEncodings.first(where: { $0.0 == encodingName }) {
            let enc = nsEncoding(pair.1)
            return String(data: data, encoding: enc)
        }
        return nil
    }

    /// Strict readability heuristic: higher = more likely natural CJK/Latin text.
    static func readabilityScore(_ s: String) -> Int {
        if s.isEmpty { return -1000 }
        var score = 0
        var cjk = 0
        var latinExtRun = 0
        var maxLatinExtRun = 0

        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0xFFFD { return -500 }
            if v < 0x20 || (v >= 0x7F && v <= 0x9F) { return -400 }
            if (v >= 0xE000 && v <= 0xF8FF) { score -= 12 } // PUA

            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                score += 4; cjk += 1; latinExtRun = 0
            } else if (0x3040...0x309F).contains(v) || (0x30A0...0x30FF).contains(v) {
                // Hiragana / Katakana
                score += 5; cjk += 1; latinExtRun = 0
            } else if (0xAC00...0xD7AF).contains(v) {
                // Hangul
                score += 4; cjk += 1; latinExtRun = 0
            } else if (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v) {
                // CJK punctuation / fullwidth
                score += 2; latinExtRun = 0
            } else if (0x20...0x7E).contains(v) {
                score += 1; latinExtRun = 0
            } else if (0xA0...0xFF).contains(v) {
                latinExtRun += 1
                maxLatinExtRun = max(maxLatinExtRun, latinExtRun)
                score -= 3
            } else if (0x2000...0x206F).contains(v) {
                // General punctuation
                score += 1; latinExtRun = 0
            } else if (0xFF61...0xFF9F).contains(v) {
                // Halfwidth katakana (common false decode artifact from GBK/Big5)
                score -= 8; latinExtRun = 0
            } else {
                score -= 2; latinExtRun = 0
            }
        }
        if maxLatinExtRun >= 3 { score -= 15 }
        if s.contains("Ã") || s.contains("Â") || s.contains("â€") { score -= 20 }
        // Bonus when decoded cleanly into CJK characters
        if cjk > 0 { score += min(cjk, 12) }
        return score
    }

    /// Bonus for valid strict UTF-8 or high-frequency Level-1 Big5/GB2312 byte pairs.
    private static func encodingConfidenceBonus(raw: Data, encodingName: String) -> Int {
        let bytes = [UInt8](raw)
        if encodingName == "UTF-8" {
            // Valid multi-byte UTF-8 is almost never accidental
            return bytes.contains(where: { $0 >= 0xC2 }) ? 12 : 0
        }
        if encodingName == "Big5" {
            var i = 0, l1 = 0, l2 = 0
            while i < bytes.count {
                let b0 = bytes[i]
                if b0 < 0x80 { i += 1; continue }
                guard i + 1 < bytes.count else { break }
                let pair = (UInt16(b0) << 8) | UInt16(bytes[i + 1])
                if (0xA440...0xC67E).contains(pair) { l1 += 1 }
                else if (0xC940...0xF9FE).contains(pair) { l2 += 1 }
                i += 2
            }
            return l1 * 3 - l2 * 2
        }
        if encodingName == "GBK" {
            var i = 0, l1 = 0, l2 = 0
            while i < bytes.count {
                let b0 = bytes[i]
                if b0 < 0x80 { i += 1; continue }
                guard i + 1 < bytes.count else { break }
                let b1 = bytes[i + 1]
                if (0xB0...0xD7).contains(b0) && (0xA1...0xFE).contains(b1) { l1 += 1 }
                else if (0xD8...0xF7).contains(b0) && (0xA1...0xFE).contains(b1) { l2 += 1 }
                i += 2
            }
            return l1 * 3 - l2 * 2
        }
        return 0
    }

    static func looksGarbled(_ s: String) -> Bool {
        if s.contains("\u{FFFD}") { return true }
        var run = 0
        for u in s.unicodeScalars {
            if (u.value >= 0x80 && u.value <= 0x9F) || u.value == 0xFFFD { return true }
            if u.value >= 0xA0 && u.value <= 0xFF {
                run += 1
                if run >= 3 { return true }
            } else {
                run = 0
            }
        }
        if s.contains("Ã") || s.contains("Â") || s.contains("â€") { return true }
        return false
    }

    /// Generate candidates directly from raw non-UTF-8 bytes (e.g., ID3v1 or ID3v2 Latin-1 frames).
    static func candidates(fromRawBytes raw: Data, originalText: String) -> [RepairCandidate] {
        guard raw.contains(where: { $0 >= 0x80 }) else { return [] }
        let baseScore = readabilityScore(originalText)
        let names = ["UTF-8", "Big5", "GBK", "Shift-JIS", "EUC-KR"]
        var seen = Set<String>([originalText])
        var results: [RepairCandidate] = []

        for name in names {
            guard let decoded = decode(raw, encodingName: name)?
                .trimmingCharacters(in: .controlCharacters.union(.whitespaces)),
                  !decoded.isEmpty,
                  !seen.contains(decoded)
            else { continue }
            let sc = readabilityScore(decoded) + encodingConfidenceBonus(raw: raw, encodingName: name)
            if sc > baseScore + 4 && sc > 0 {
                seen.insert(decoded)
                results.append(RepairCandidate(encodingName: name, text: decoded, score: sc))
            }
        }
        return Array(results.sorted { $0.score > $1.score }.prefix(3))
    }

    /// Generate candidates from an already-mojibake String (e.g., UTF-8 mis-decoded as Latin-1/CP1252).
    static func candidates(fromMojibake text: String) -> [RepairCandidate] {
        let baseScore = readabilityScore(text)
        var byteOptions: [Data] = []
        if let cp = text.data(using: .windowsCP1252) { byteOptions.append(cp) }
        if let l1 = text.data(using: .isoLatin1), !byteOptions.contains(l1) { byteOptions.append(l1) }
        guard !byteOptions.isEmpty else { return [] }

        let names = ["UTF-8", "Big5", "GBK", "Shift-JIS", "EUC-KR"]
        var seen = Set<String>([text])
        var results: [RepairCandidate] = []

        for raw in byteOptions {
            guard raw.contains(where: { $0 >= 0x80 }) else { continue }
            for name in names {
                guard let decoded = decode(raw, encodingName: name)?
                    .trimmingCharacters(in: .controlCharacters.union(.whitespaces)),
                      !decoded.isEmpty,
                      !seen.contains(decoded)
                else { continue }
                let sc = readabilityScore(decoded) + encodingConfidenceBonus(raw: raw, encodingName: name)
                if sc > baseScore + 4 && sc > 0 {
                    seen.insert(decoded)
                    results.append(RepairCandidate(encodingName: name, text: decoded, score: sc))
                }
            }
        }
        return Array(results.sorted { $0.score > $1.score }.prefix(3))
    }

    /// Produce a unique `<stem> (fixed).<ext>` destination URL beside the original file.
    static func fixedOutputURL(for url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent("\(stem) (fixed)").appendingPathExtension(ext)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem) (fixed \(n))").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }
}
