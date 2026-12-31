import Foundation

enum MetadataWriteError: LocalizedError {
    case invalidHeader(String)
    case ioFailed(String)
    case verifyFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidHeader(let m): return m
        case .ioFailed(let m): return m
        case .verifyFailed(let m): return m
        }
    }
}

/// Lossless pure-Swift FLAC VORBIS_COMMENT writer.
/// Uses existing PADDING space for fast in-place updates when possible;
/// otherwise streams metadata + untouched audio frames to a new/temp file.
enum FLACMetadataWriter {
    private struct Block {
        let type: UInt8
        let payload: Data
    }

    private static func readU32LE(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) | UInt32(d[o + 1]) << 8 | UInt32(d[o + 2]) << 16 | UInt32(d[o + 3]) << 24
    }

    private static func appendU32LE(_ out: inout Data, _ v: UInt32) {
        out.append(UInt8(v & 0xFF))
        out.append(UInt8((v >> 8) & 0xFF))
        out.append(UInt8((v >> 16) & 0xFF))
        out.append(UInt8((v >> 24) & 0xFF))
    }

    private static func parseVorbisComment(_ data: Data) -> (vendor: Data, entries: [(String, String)])? {
        guard data.count >= 8 else { return nil }
        let b = Data(data)
        let vLen = Int(readU32LE(b, 0))
        guard vLen >= 0, 4 + vLen + 4 <= b.count else { return nil }
        let vendor = b.subdata(in: 4..<(4 + vLen))
        var pos = 4 + vLen
        let count = Int(readU32LE(b, pos))
        pos += 4
        var entries: [(String, String)] = []
        for _ in 0..<count {
            guard pos + 4 <= b.count else { break }
            let len = Int(readU32LE(b, pos))
            pos += 4
            guard len >= 0, pos + len <= b.count else { break }
            let str = String(decoding: b.subdata(in: pos..<(pos + len)), as: UTF8.self)
            pos += len
            if let eq = str.firstIndex(of: "=") {
                entries.append((String(str[..<eq]), String(str[str.index(after: eq)...])))
            }
        }
        return (vendor, entries)
    }

    private static func buildVorbisComment(vendor: Data, entries: [(String, String)]) -> Data {
        var out = Data()
        appendU32LE(&out, UInt32(vendor.count))
        out.append(vendor)
        appendU32LE(&out, UInt32(entries.count))
        for (k, v) in entries {
            let line = Data("\(k)=\(v)".utf8)
            appendU32LE(&out, UInt32(line.count))
            out.append(line)
        }
        return out
    }

    private static func blockHeader(type: UInt8, length: Int, isLast: Bool) -> Data {
        let b0 = (isLast ? UInt8(0x80) : UInt8(0x00)) | (type & 0x7F)
        return Data([
            b0,
            UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF),
            UInt8(length & 0xFF),
        ])
    }

    private static func streamCopy(from src: FileHandle, to dst: FileHandle, chunkSize: Int = 1_048_576) throws {
        while true {
            let chunk = try src.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            try dst.write(contentsOf: chunk)
        }
    }

    /// Updates Vorbis comments keyed by uppercase FLAC field name (e.g., "TITLE", "ARTIST").
    /// Returns the URL of the resulting file (new file or overwritten original).
    @discardableResult
    static func writeTags(url: URL, updates: [String: String], mode: TagWriteMode) throws -> URL {
        guard !updates.isEmpty else { return url }
        let upperUpdates = Dictionary(uniqueKeysWithValues: updates.map { ($0.key.uppercased(), $0.value) })

        let src: FileHandle
        do { src = try FileHandle(forReadingFrom: url) }
        catch { throw MetadataWriteError.ioFailed("Cannot open FLAC: \(error.localizedDescription)") }
        defer { try? src.close() }

        guard let magic = try src.read(upToCount: 4), magic == Data("fLaC".utf8) else {
            throw MetadataWriteError.invalidHeader("Not a valid FLAC file (missing fLaC header)")
        }

        var blocks: [Block] = []
        var audioOffset: UInt64 = 4
        while true {
            guard let hd = try src.read(upToCount: 4), hd.count == 4 else {
                throw MetadataWriteError.invalidHeader("Unexpected EOF while reading FLAC metadata blocks")
            }
            let isLast = (hd[0] & 0x80) != 0
            let bType = hd[0] & 0x7F
            let bLen = (Int(hd[1]) << 16) | (Int(hd[2]) << 8) | Int(hd[3])
            guard bLen <= 64_000_000 else {
                throw MetadataWriteError.invalidHeader("FLAC metadata block too large (\(bLen) bytes)")
            }
            let payload = bLen > 0 ? (try src.read(upToCount: bLen) ?? Data()) : Data()
            guard payload.count == bLen else {
                throw MetadataWriteError.invalidHeader("Truncated FLAC metadata block")
            }
            blocks.append(Block(type: bType, payload: payload))
            audioOffset += UInt64(4 + bLen)
            if isLast { break }
        }

        // Rebuild VORBIS_COMMENT block (preserve vendor & untouched comments)
        var vendor = Data("AudioInspector".utf8)
        var comments: [(String, String)] = []
        var existingVorbisIdx: Int? = nil
        for (idx, blk) in blocks.enumerated() where blk.type == 4 {
            if let parsed = parseVorbisComment(blk.payload) {
                vendor = parsed.vendor
                comments = parsed.entries
                existingVorbisIdx = idx
                break
            }
        }

        var applied = Set<String>()
        comments = comments.map { (k, v) in
            let up = k.uppercased()
            if let newVal = upperUpdates[up], !applied.contains(up) {
                applied.insert(up)
                return (k, newVal)
            }
            return (k, v)
        }
        for (k, v) in upperUpdates.sorted(by: { $0.key < $1.key }) where !applied.contains(k) {
            comments.append((k, v))
        }
        let newVorbisPayload = buildVorbisComment(vendor: vendor, entries: comments)

        // Separate non-padding blocks and calculate old padding size
        let oldMetaBytes = Int(audioOffset - 4)
        var nonPadding: [Block] = blocks.filter { $0.type != 1 }
        if let idx = nonPadding.firstIndex(where: { $0.type == 4 }) {
            nonPadding[idx] = Block(type: 4, payload: newVorbisPayload)
        } else {
            // Insert right after STREAMINFO (index 0)
            let insertAt = min(1, nonPadding.count)
            nonPadding.insert(Block(type: 4, payload: newVorbisPayload), at: insertAt)
        }
        _ = existingVorbisIdx

        let coreBytes = nonPadding.reduce(0) { $0 + 4 + $1.payload.count }
        var finalBlocks = nonPadding
        let canPatchInPlace = (mode == .overwrite) && (coreBytes == oldMetaBytes || oldMetaBytes - coreBytes >= 4)

        if canPatchInPlace {
            let padTotal = oldMetaBytes - coreBytes
            if padTotal >= 4 {
                finalBlocks.append(Block(type: 1, payload: Data(count: padTotal - 4)))
            }
        } else if coreBytes < oldMetaBytes && oldMetaBytes - coreBytes >= 4 {
            finalBlocks.append(Block(type: 1, payload: Data(count: oldMetaBytes - coreBytes - 4)))
        } else if coreBytes > oldMetaBytes {
            // Add small 4 KB padding for future fast updates
            finalBlocks.append(Block(type: 1, payload: Data(count: 4096)))
        }

        var metaData = Data("fLaC".utf8)
        for (i, blk) in finalBlocks.enumerated() {
            let isLast = (i == finalBlocks.count - 1)
            metaData.append(blockHeader(type: blk.type, length: blk.payload.count, isLast: isLast))
            metaData.append(blk.payload)
        }

        let targetURL: URL
        if canPatchInPlace {
            // Exact same header size: write only metadata bytes without touching audio frames.
            do {
                let fh = try FileHandle(forUpdating: url)
                defer { try? fh.close() }
                try fh.seek(toOffset: 0)
                try fh.write(contentsOf: metaData)
                try fh.synchronize()
            } catch {
                throw MetadataWriteError.ioFailed("In-place FLAC write failed: \(error.localizedDescription)")
            }
            targetURL = url
        } else {
            let fm = FileManager.default
            let destURL: URL
            let tmpURL: URL
            if mode == .newFile {
                destURL = EncodingRepair.fixedOutputURL(for: url)
                tmpURL = destURL
            } else {
                destURL = url
                tmpURL = url.deletingLastPathComponent()
                    .appendingPathComponent(".\(UUID().uuidString).tmp.flac")
            }
            do {
                fm.createFile(atPath: tmpURL.path, contents: nil)
                let dst = try FileHandle(forWritingTo: tmpURL)
                defer { try? dst.close() }
                try dst.write(contentsOf: metaData)
                try src.seek(toOffset: audioOffset)
                try streamCopy(from: src, to: dst)
                try dst.synchronize()
            } catch {
                try? fm.removeItem(at: tmpURL)
                throw MetadataWriteError.ioFailed("Failed writing FLAC: \(error.localizedDescription)")
            }

            if mode == .overwrite {
                do {
                    _ = try fm.replaceItemAt(destURL, withItemAt: tmpURL)
                } catch {
                    try? fm.removeItem(at: tmpURL)
                    throw MetadataWriteError.ioFailed("Failed replacing original FLAC: \(error.localizedDescription)")
                }
            }
            targetURL = destURL
        }

        // Post-write verification
        let reread = Analyzer.flacTags(url: targetURL)
        for (k, expected) in upperUpdates {
            guard let actual = reread.first(where: { $0.0.uppercased() == k })?.1, actual == expected else {
                throw MetadataWriteError.verifyFailed("Verification failed for FLAC tag '\(k)'")
            }
        }
        return targetURL
    }
}
