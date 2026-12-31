import Foundation

/// Pure-Swift ID3v2.3/v2.4 reader & writer + ID3v1/v1.1 reader for MP3 files.
/// Keeps exact raw bytes for Latin-1 / ID3v1 frames so Big5/GBK/Shift-JIS mojibake
/// can be accurately recovered and written back as UTF-16LE (ID3v2.3) without touching audio frames.
enum ID3TagTool {
    struct RawTag {
        let frameID: String      // e.g. "TIT2", "TPE1"
        let text: String
        let rawBytes: Data?      // non-nil when declared ISO-8859-1 / ID3v1 and contains >= 0x80
        let fromID3v1: Bool
    }

    private struct RawFrame {
        let id: String
        let flags: (UInt8, UInt8)
        let payload: Data
    }

    private static let id3v1Genres: [String] = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop",
        "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock",
        "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack",
        "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
        "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
    ]

    private static func readSynchsafe(_ d: Data, _ o: Int) -> Int {
        ((Int(d[o]) & 0x7F) << 21) | ((Int(d[o + 1]) & 0x7F) << 14)
            | ((Int(d[o + 2]) & 0x7F) << 7) | (Int(d[o + 3]) & 0x7F)
    }

    private static func writeSynchsafe(_ v: Int) -> Data {
        Data([
            UInt8((v >> 21) & 0x7F),
            UInt8((v >> 14) & 0x7F),
            UInt8((v >> 7) & 0x7F),
            UInt8(v & 0x7F),
        ])
    }

    private static func readU32BE(_ d: Data, _ o: Int) -> Int {
        (Int(d[o]) << 24) | (Int(d[o + 1]) << 16) | (Int(d[o + 2]) << 8) | Int(d[o + 3])
    }

    private static func writeU32BE(_ v: Int) -> Data {
        Data([
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF),
        ])
    }

    private static func trimNulls(_ d: Data) -> Data {
        var bytes = [UInt8](d)
        while let last = bytes.last, last == 0 { bytes.removeLast() }
        return Data(bytes)
    }

    private static func decodeTextPayload(_ payload: Data) -> (text: String, rawBytes: Data?) {
        guard !payload.isEmpty else { return ("", nil) }
        let encByte = payload[payload.startIndex]
        let body = payload.subdata(in: (payload.startIndex + 1)..<payload.endIndex)
        switch encByte {
        case 0: // ISO-8859-1 (frequent source of Big5/GBK/Shift-JIS mojibake)
            let trimmed = trimNulls(body)
            let text = String(data: trimmed, encoding: .isoLatin1) ?? String(decoding: trimmed, as: UTF8.self)
            let hasHigh = trimmed.contains(where: { $0 >= 0x80 })
            return (text, hasHigh ? trimmed : nil)
        case 1: // UTF-16 with BOM
            var b = body
            // strip trailing double nulls
            while b.count >= 2 && b[b.endIndex - 1] == 0 && b[b.endIndex - 2] == 0 {
                b.removeLast(2)
            }
            let text = String(data: b, encoding: .utf16) ?? String(decoding: b, as: UTF8.self)
            return (text, nil)
        case 2: // UTF-16BE without BOM
            var b = body
            while b.count >= 2 && b[b.endIndex - 1] == 0 && b[b.endIndex - 2] == 0 {
                b.removeLast(2)
            }
            let text = String(data: b, encoding: .utf16BigEndian) ?? ""
            return (text, nil)
        case 3: // UTF-8
            let trimmed = trimNulls(body)
            let text = String(data: trimmed, encoding: .utf8) ?? String(decoding: trimmed, as: UTF8.self)
            return (text, nil)
        default:
            let trimmed = trimNulls(body)
            return (String(decoding: trimmed, as: UTF8.self), nil)
        }
    }

    private static func encodeUTF16LEFramePayload(_ text: String) -> Data {
        var out = Data([0x01, 0xFF, 0xFE]) // UTF-16 with LE BOM
        if let encoded = text.data(using: .utf16LittleEndian) {
            out.append(encoded)
        }
        return out
    }

    private static func parseID3v2(from fh: FileHandle) throws -> (version: Int, audioOffset: UInt64, frames: [RawFrame])? {
        try fh.seek(toOffset: 0)
        guard let hdr = try fh.read(upToCount: 10), hdr.count == 10,
              hdr[0] == 0x49, hdr[1] == 0x44, hdr[2] == 0x33 else { return nil } // "ID3"
        let major = Int(hdr[3])
        guard major == 3 || major == 4 else { return nil }
        let flags = hdr[5]
        let tagSize = readSynchsafe(hdr, 6)
        guard tagSize >= 0, tagSize < 64_000_000 else { return nil }
        let tagData = tagSize > 0 ? (try fh.read(upToCount: tagSize) ?? Data()) : Data()
        guard tagData.count == tagSize else { return nil }

        var pos = 0
        // Skip extended header if present
        if (flags & 0x40) != 0 && pos + 4 <= tagData.count {
            let extSize = major == 4 ? readSynchsafe(tagData, pos) : readU32BE(tagData, pos)
            pos += (major == 4 ? extSize : extSize + 4)
        }

        var frames: [RawFrame] = []
        while pos + 10 <= tagData.count {
            if tagData[pos] == 0 { break } // padding
            guard let id = String(bytes: tagData[pos..<(pos + 4)], encoding: .ascii),
                  id.range(of: "^[A-Z0-9]{4}$", options: .regularExpression) != nil else { break }
            let fSize = major == 4 ? readSynchsafe(tagData, pos + 4) : readU32BE(tagData, pos + 4)
            let fFlags = (tagData[pos + 8], tagData[pos + 9])
            pos += 10
            guard fSize >= 0, pos + fSize <= tagData.count else { break }
            let payload = tagData.subdata(in: pos..<(pos + fSize))
            pos += fSize
            frames.append(RawFrame(id: id, flags: fFlags, payload: payload))
        }
        return (major, UInt64(10 + tagSize), frames)
    }

    private static func parseID3v1(from fh: FileHandle) -> [RawTag] {
        guard let end = try? fh.seekToEnd(), end >= 128 else { return [] }
        do { try fh.seek(toOffset: end - 128) } catch { return [] }
        guard let d = try? fh.read(upToCount: 128), d.count == 128,
              d[0] == 0x54, d[1] == 0x41, d[2] == 0x47 else { return [] } // "TAG"

        func field(_ range: Range<Int>, id: String) -> RawTag? {
            let raw = trimNulls(d.subdata(in: range))
            guard !raw.isEmpty else { return nil }
            let trimmed = String(data: raw, encoding: .isoLatin1)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard !trimmed.isEmpty else { return nil }
            let hasHigh = raw.contains(where: { $0 >= 0x80 })
            return RawTag(frameID: id, text: trimmed, rawBytes: hasHigh ? raw : nil, fromID3v1: true)
        }

        var out: [RawTag] = []
        if let t = field(3..<33, id: "TIT2") { out.append(t) }
        if let a = field(33..<63, id: "TPE1") { out.append(a) }
        if let al = field(63..<93, id: "TALB") { out.append(al) }
        if let y = field(93..<97, id: "TYER") { out.append(y) }
        if d[125] == 0 && d[126] != 0 {
            out.append(RawTag(frameID: "TRCK", text: "\(d[126])", rawBytes: nil, fromID3v1: true))
        }
        let g = Int(d[127])
        if g < id3v1Genres.count {
            out.append(RawTag(frameID: "TCON", text: id3v1Genres[g], rawBytes: nil, fromID3v1: true))
        }
        return out
    }

    static func readRawTags(url: URL) -> [RawTag] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }

        var tags: [RawTag] = []
        if let v2 = try? parseID3v2(from: fh) {
            for f in v2.frames where f.id.hasPrefix("T") && f.id != "TXXX" {
                let (text, raw) = decodeTextPayload(f.payload)
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    tags.append(RawTag(frameID: f.id, text: clean, rawBytes: raw, fromID3v1: false))
                }
            }
        }

        let existingIDs = Set(tags.map { $0.frameID })
        for v1 in parseID3v1(from: fh) {
            if v1.frameID == "TYER" && existingIDs.contains("TDRC") { continue }
            if !existingIDs.contains(v1.frameID) {
                tags.append(v1)
            }
        }
        return tags
    }

    private static func streamCopy(from src: FileHandle, to dst: FileHandle, chunkSize: Int = 1_048_576) throws {
        while true {
            let chunk = try src.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            try dst.write(contentsOf: chunk)
        }
    }

    /// Writes updated ID3v2.3 text frames as UTF-16LE with BOM.
    /// Audio frames after the original ID3v2 header are copied verbatim without re-encoding.
    @discardableResult
    static func writeTags(url: URL, updates: [String: String], mode: TagWriteMode) throws -> URL {
        guard !updates.isEmpty else { return url }
        let upperUpdates = Dictionary(uniqueKeysWithValues: updates.map { ($0.key.uppercased(), $0.value) })

        let src: FileHandle
        do { src = try FileHandle(forReadingFrom: url) }
        catch { throw MetadataWriteError.ioFailed("Cannot open MP3: \(error.localizedDescription)") }
        defer { try? src.close() }

        let parsed = try? parseID3v2(from: src)
        var frames: [RawFrame] = parsed?.frames ?? []
        let audioOffset: UInt64 = parsed?.audioOffset ?? 0

        var applied = Set<String>()
        frames = frames.map { f in
            if let newVal = upperUpdates[f.id], !applied.contains(f.id) {
                applied.insert(f.id)
                return RawFrame(id: f.id, flags: (0, 0), payload: encodeUTF16LEFramePayload(newVal))
            }
            return f
        }
        for (fid, newVal) in upperUpdates.sorted(by: { $0.key < $1.key }) where !applied.contains(fid) {
            frames.append(RawFrame(id: fid, flags: (0, 0), payload: encodeUTF16LEFramePayload(newVal)))
        }

        // Build ID3v2.3 frame bytes
        var body = Data()
        for f in frames {
            guard f.id.utf8.count == 4 else { continue }
            body.append(Data(f.id.utf8))
            body.append(writeU32BE(f.payload.count))
            body.append(Data([f.flags.0, f.flags.1]))
            body.append(f.payload)
        }

        // Build ID3v2.3 header (version 2.3.0, flags 0)
        var tagData = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00])
        tagData.append(writeSynchsafe(body.count))
        tagData.append(body)

        let fm = FileManager.default
        let destURL: URL
        let tmpURL: URL
        if mode == .newFile {
            destURL = EncodingRepair.fixedOutputURL(for: url)
            tmpURL = destURL
        } else {
            destURL = url
            tmpURL = url.deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString).tmp.mp3")
        }

        do {
            fm.createFile(atPath: tmpURL.path, contents: nil)
            let dst = try FileHandle(forWritingTo: tmpURL)
            defer { try? dst.close() }
            try dst.write(contentsOf: tagData)
            try src.seek(toOffset: audioOffset)
            try streamCopy(from: src, to: dst)
            try dst.synchronize()
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw MetadataWriteError.ioFailed("Failed writing MP3: \(error.localizedDescription)")
        }

        if mode == .overwrite {
            do {
                _ = try fm.replaceItemAt(destURL, withItemAt: tmpURL)
            } catch {
                try? fm.removeItem(at: tmpURL)
                throw MetadataWriteError.ioFailed("Failed replacing original MP3: \(error.localizedDescription)")
            }
        }

        // Post-write verification
        let reread = readRawTags(url: destURL)
        for (fid, expected) in upperUpdates {
            guard let actual = reread.first(where: { $0.frameID == fid })?.text, actual == expected else {
                throw MetadataWriteError.verifyFailed("Verification failed for MP3 frame '\(fid)'")
            }
        }
        return destURL
    }
}
