import Foundation

/// Reads RIFF chunk headers and pdta/phdr. All other payloads are skipped by seeking.
enum SF2PresetParser {
    enum ParseError: Error, Equatable {
        case invalidRIFF, truncated, emptyChunk, chunkLimit, missingPresetHeaders, invalidPresetHeaders
    }

    private static let maximumChunks = 10_000

    static func parse(url: URL) throws -> [SoundFontPreset] {
        try Task.checkCancellation()
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }

        let fileEnd = try file.seekToEnd()
        let header = try read(file, at: 0, count: 12)
        guard fourCC(header, at: 0) == "RIFF", fourCC(header, at: 8) == "sfbk" else {
            throw ParseError.invalidRIFF
        }
        let riffEnd = 8 + UInt64(littleEndian(header, at: 4, count: 4))
        guard riffEnd >= 12, riffEnd + riffEnd % 2 <= fileEnd else { throw ParseError.truncated }

        var presets: [SoundFontPreset]?
        var remaining = maximumChunks
        try walkChunks(file, from: 12, to: riffEnd, remaining: &remaining) { id, start, end, remaining in
            guard id == "LIST" else { return }
            guard end - start >= 4 else { throw ParseError.truncated }
            let type = try read(file, at: start, count: 4)
            guard fourCC(type, at: 0) == "pdta" else { return }
            try walkChunks(file, from: start + 4, to: end, remaining: &remaining) { id, start, end, _ in
                guard id == "phdr" else { return }
                guard presets == nil else { throw ParseError.invalidPresetHeaders }
                presets = try parseHeaders(file, start: start, size: Int(end - start))
            }
        }
        try Task.checkCancellation()
        guard let presets else { throw ParseError.missingPresetHeaders }
        return presets
    }

    private static func walkChunks(
        _ file: FileHandle, from start: UInt64, to end: UInt64,
        remaining: inout Int,
        visit: (String, UInt64, UInt64, inout Int) throws -> Void
    ) throws {
        var offset = start
        while offset < end {
            try Task.checkCancellation()
            guard remaining > 0 else { throw ParseError.chunkLimit }
            remaining -= 1
            guard end - offset >= 8 else { throw ParseError.truncated }
            let header = try read(file, at: offset, count: 8)
            let size = UInt64(littleEndian(header, at: 4, count: 4))
            guard size > 0 else { throw ParseError.emptyChunk }
            let body = offset + 8
            let next = body + size + size % 2
            guard next <= end else { throw ParseError.truncated }
            try visit(fourCC(header, at: 0), body, body + size, &remaining)
            offset = next
        }
    }

    private static func parseHeaders(_ file: FileHandle, start: UInt64, size: Int) throws -> [SoundFontPreset] {
        let stride = 38
        // The terminal preset bag index is 16-bit, and each preset consumes at least one bag.
        guard size >= stride, size % stride == 0, size / stride <= 65_536 else {
            throw ParseError.invalidPresetHeaders
        }
        let data = try read(file, at: start, count: size)
        guard name(in: data, at: size - stride) == "EOP" else { throw ParseError.invalidPresetHeaders }

        return try Swift.stride(from: 0, to: size - stride, by: stride).compactMap { offset in
            try Task.checkCancellation()
            let program = Int(littleEndian(data, at: offset + 20, count: 2))
            let bank = Int(littleEndian(data, at: offset + 22, count: 2))
            guard bank < 128, program < 128 else { return nil }
            return SoundFontPreset(bank: bank, program: program, name: name(in: data, at: offset))
        }
    }

    private static func read(_ file: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try file.seek(toOffset: offset)
        guard let data = try file.read(upToCount: count), data.count == count else { throw ParseError.truncated }
        return data
    }

    private static func fourCC(_ data: Data, at offset: Int) -> String {
        String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
    }

    private static func littleEndian(_ data: Data, at offset: Int, count: Int) -> UInt32 {
        (0..<count).reduce(0) { $0 | (UInt32(data[offset + $1]) << ($1 * 8)) }
    }

    private static func name(in data: Data, at offset: Int) -> String {
        String(decoding: data[offset..<(offset + 20)].prefix { $0 != 0 }, as: UTF8.self)
    }
}
