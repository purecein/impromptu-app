import Foundation

/// SMF Format 0 바이너리를 외부 라이브러리 없이 직접 생성하는 유틸리티.
struct MIDIFileWriter {
    static let ppqn: UInt16 = 480
    static let commonTime = TimeSignature(numerator: 4, denominator: 4)

    // MARK: - Public API

    /// tracks 딕셔너리를 파일로 저장하고 저장된 URL 배열을 반환.
    /// directory를 지정하면 해당 경로에 저장, nil이면 기본 경로(~/Documents/Impromptu/)를 사용.
    static func save(
        tracks: [String: [TimedMIDIEvent]],
        startHostTime: UInt64,
        bpm: Int,
        timeSignature: TimeSignature = commonTime,
        date: Date,
        directory: URL? = nil,
        instrumentName: String = "",
        soundFontTag: String = ""
    ) throws -> [URL] {
        let dir = directory ?? savesDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let prefix = "Impromptu_\(dateString(from: date))"
        let orderedTracks = tracks.sorted(by: { $0.key < $1.key })
        let stems = orderedTracks.map { source, _ in
            tracks.count > 1 ? boundedPortStem(prefix: "\(prefix)_", source: source) : prefix
        }

        while true {
            let urls = try plannedURLs(in: dir, stems: stems)
            var savedURLs: [URL] = []
            do {
                for (track, url) in zip(orderedTracks, urls) {
                    let data = buildSMF(
                        events: track.value, startHostTime: startHostTime, bpm: bpm,
                        timeSignature: timeSignature,
                        instrumentName: instrumentName, soundFontTag: soundFontTag)
                    try data.write(to: url, options: .withoutOverwriting)
                    savedURLs.append(url)
                }
                return savedURLs
            } catch {
                // If another writer claimed a planned name, release this batch before replanning.
                for url in savedURLs { try FileManager.default.removeItem(at: url) }
                guard (error as? CocoaError)?.code == .fileWriteFileExists else { throw error }
            }
        }
    }

    private static func plannedURLs(in directory: URL, stems: [String]) throws -> [URL] {
        let fileManager = FileManager.default
        var reserved = Set(try fileManager.contentsOfDirectory(atPath: directory.path).map(collisionKey))
        return stems.map { stem in
            var number = 1
            while true {
                let suffix = number == 1 ? "" : "_\(number)"
                let filename = "\(stem)\(suffix).mid"
                let url = directory.appendingPathComponent(filename)
                if !fileManager.fileExists(atPath: url.path),
                   reserved.insert(collisionKey(filename)).inserted {
                    return url
                }
                number += 1
            }
        }
    }

    private static func collisionKey(_ filename: String) -> String {
        filename.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func safePortSuffix(_ name: String) -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Port" }
        let reserved = CharacterSet(charactersIn: #"/:\?*"<>|"#).union(.controlCharacters)
        return name.components(separatedBy: reserved).joined(separator: "-")
    }

    private static func boundedPortStem(prefix: String, source: String) -> String {
        // Reserve room for ".mid" and every possible numeric suffix.
        var remaining = 200 - prefix.utf8.count - ".mid".utf8.count - "_\(Int.max)".utf8.count
        var result = prefix
        for character in safePortSuffix(source) {
            let text = String(character)
            let bytes = max(text.utf8.count, text.decomposedStringWithCanonicalMapping.utf8.count)
            guard bytes <= remaining else { break }
            result.append(character)
            remaining -= bytes
        }
        return result == prefix ? prefix + "Port" : result
    }

    // MARK: - SMF Builder

    static func inPlaybackOrder(_ events: [TimedMIDIEvent]) -> [TimedMIDIEvent] {
        // Swift's stable sort keeps arrival order for equal host timestamps.
        events.sorted { $0.hostTime < $1.hostTime }
    }

    static func buildSMF(
        events: [TimedMIDIEvent],
        startHostTime: UInt64,
        bpm: Int,
        timeSignature: TimeSignature = commonTime,
        instrumentName: String = "",
        soundFontTag: String = ""
    ) -> Data {
        let sorted = inPlaybackOrder(events)

        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)

        let nsPerBeat = 60_000_000_000.0 / Double(max(bpm, 1))
        let nsPerTick = nsPerBeat / Double(ppqn)

        var track = Data()

        // Tempo meta event (delta = 0)
        let tempo = UInt32(60_000_000 / max(bpm, 1))
        track += [0x00, 0xFF, 0x51, 0x03]
        track += [UInt8((tempo >> 16) & 0xFF),
                  UInt8((tempo >> 8) & 0xFF),
                  UInt8(tempo & 0xFF)]
        track += [0] + timeSignatureEvent(timeSignature)

        if !instrumentName.isEmpty || SoundFontMIDIMetadata.decode(soundFontTag) != nil {
            track += metaEvent(type: 0x03, text: instrumentName)
            track += metaEvent(type: 0x04, text: instrumentName)
        }
        if !soundFontTag.isEmpty { track += metaEvent(type: 0x01, text: soundFontTag) }

        var previousTick: UInt32 = 0
        for te in sorted {
            let elapsed = te.hostTime > startHostTime ? te.hostTime - startHostTime : 0
            let elapsedNs = Double(elapsed) * Double(timebase.numer) / Double(timebase.denom)
            let tick = UInt32(min(elapsedNs / nsPerTick, Double(UInt32.max)))

            track += vlq(tick - previousTick)
            track += midiBytes(for: te.event)
            previousTick = tick
        }

        // End of Track (delta = 0)
        track += [0x00, 0xFF, 0x2F, 0x00]

        // Assemble full SMF
        var smf = Data()
        smf += [0x4D, 0x54, 0x68, 0x64]   // "MThd"
        smf += bigEndian32(6)              // chunk length = 6
        smf += bigEndian16(0)              // format 0
        smf += bigEndian16(1)              // 1 track
        smf += bigEndian16(ppqn)           // 480 PPQN
        smf += [0x4D, 0x54, 0x72, 0x6B]   // "MTrk"
        smf += bigEndian32(UInt32(track.count))
        smf += track
        return smf
    }

    // MARK: - SMF Builder (tick 기반)

    /// Creates an SMF from tick-based events.
    static func buildSMFFromTicks(
        tickEvents: [TickedMIDIEvent],
        ppqn: UInt16,
        bpm: Int,
        timeSignature: TimeSignature = commonTime,
        trackName: String = "",
        instrumentName: String = "",
        soundFontTag: String = ""
    ) -> Data {
        var track = Data()

        // Tempo meta event (delta = 0)
        let tempo = UInt32(60_000_000 / max(bpm, 1))
        track += [0x00, 0xFF, 0x51, 0x03]
        track += [UInt8((tempo >> 16) & 0xFF),
                  UInt8((tempo >> 8)  & 0xFF),
                  UInt8(tempo         & 0xFF)]
        track += [0] + timeSignatureEvent(timeSignature)

        let hasPresetMetadata = SoundFontMIDIMetadata.decode(soundFontTag) != nil
        if !trackName.isEmpty || hasPresetMetadata { track += metaEvent(type: 0x03, text: trackName) }
        if !instrumentName.isEmpty || hasPresetMetadata { track += metaEvent(type: 0x04, text: instrumentName) }
        if !soundFontTag.isEmpty   { track += metaEvent(type: 0x01, text: soundFontTag) }

        let sorted = tickEvents.sorted { $0.absoluteTick < $1.absoluteTick }
        var prevTick: UInt32 = 0
        for te in sorted {
            let delta = te.absoluteTick - prevTick
            prevTick  = te.absoluteTick
            track += vlq(delta)
            track += midiBytes(for: te.event)
        }

        // End of Track
        track += [0x00, 0xFF, 0x2F, 0x00]

        var smf = Data()
        smf += [0x4D, 0x54, 0x68, 0x64]
        smf += bigEndian32(6)
        smf += bigEndian16(0)              // format 0
        smf += bigEndian16(1)              // 1 track
        smf += bigEndian16(ppqn)
        smf += [0x4D, 0x54, 0x72, 0x6B]
        smf += bigEndian32(UInt32(track.count))
        smf += track
        return smf
    }

    /// A tempo edit applies one BPM to all tempo events, including the initial tempo.
    static func editingMetadata(
        in data: Data, bpm: Int?, timeSignature: TimeSignature?
    ) throws -> (data: Data, bpm: Int, timeSignature: TimeSignature) {
        let parsed = try MIDIFileReader.parse(data: data, forEditing: true)
        var extraBytes = 0
        let needsInitialTempo = bpm != nil && !hasInitialTempo(in: data, parsed: parsed)
        if needsInitialTempo { extraBytes += 7 }
        if timeSignature != nil, parsed.firstTimeSignatureRange == nil { extraBytes += 8 }
        let trackLength = parsed.trackRange.count + extraBytes
        guard let encodedLength = UInt32(exactly: trackLength) else { throw MetadataEditError.trackTooLarge }

        var edited = data
        var insertedTempo: [UInt8] = []
        if let bpm {
            guard (4...60_000_000).contains(bpm) else { throw MetadataEditError.invalidTempo }
            let micros = UInt32(60_000_000 / bpm)
            let payload = Array(bigEndian32(micros).dropFirst())
            for range in parsed.tempoPayloads {
                edited.replaceSubrange(range, with: payload)
            }
            if needsInitialTempo { insertedTempo = [0, 0xFF, 0x51, 3] + payload }
        }
        if let timeSignature {
            edited = replacingTimeSignature(in: edited, parsed: parsed, with: timeSignature)
        }
        if !insertedTempo.isEmpty {
            let start = parsed.trackRange.lowerBound
            edited.replaceSubrange(start..<start, with: insertedTempo)
            edited.replaceSubrange((start - 4)..<start, with: bigEndian32(encodedLength))
        }
        return (edited, bpm ?? parsed.bpm,
                timeSignature.map(normalizedTimeSignature) ?? parsed.timeSignature)
    }

    private static func hasInitialTempo(in data: Data, parsed: MIDIParseResult) -> Bool {
        guard let firstTempo = parsed.tempoPayloads.first else { return false }
        var position = parsed.trackRange.lowerBound
        var runningStatus: UInt8 = 0

        // The strict reader already validated the event boundaries and all VLQs.
        // Only scan the prefix through the first tempo or nonzero delta.
        func readVLQ() -> Int {
            var value = 0
            while true {
                let byte = data[position]
                position += 1
                value = (value << 7) | Int(byte & 0x7F)
                if byte < 0x80 { return value }
            }
        }

        while position < firstTempo.lowerBound {
            guard readVLQ() == 0 else { return false }
            let byte = data[position]
            if byte >= 0x80 { position += 1 }
            switch byte {
            case 0xFF, 0xF0, 0xF7:
                if byte == 0xFF { position += 1 } // Meta type
                let length = readVLQ()
                if position == firstTempo.lowerBound { return true }
                position += length
            default:
                if byte >= 0x80 { runningStatus = byte }
                let kind = runningStatus & 0xF0
                position += kind == 0xC0 || kind == 0xD0 ? 1 : 2
            }
        }
        return false
    }

    enum MetadataEditError: Error {
        case invalidTempo
        case trackTooLarge
    }

    static func replacingTimeSignature(
        in data: Data, parsed: MIDIParseResult, with signature: TimeSignature
    ) -> Data {
        var edited = data
        let event = timeSignatureEvent(signature)
        if let range = parsed.firstTimeSignaturePayload, range.count == 4 {
            let start = range.lowerBound
            edited[start] = event[3]
            if data[start + 1] != event[4] {
                edited[start + 1] = event[4]
                edited[start + 2] = event[5]
            }
            return edited
        }

        let trackStart = parsed.trackRange.lowerBound
        let range = parsed.firstTimeSignatureRange ?? trackStart..<trackStart
        // A new event gets a zero delta, leaving the original first event's delta in place.
        // Replacing an existing event retains its original delta, including in imported files.
        let bytes = parsed.firstTimeSignatureRange == nil ? [0] + event : event
        edited.replaceSubrange(range, with: bytes)
        let trackLength = parsed.trackRange.count + bytes.count - range.count
        if trackLength != parsed.trackRange.count {
            edited.replaceSubrange((trackStart - 4)..<trackStart, with: bigEndian32(UInt32(trackLength)))
        }
        return edited
    }

    static func normalizedTimeSignature(_ signature: TimeSignature) -> TimeSignature {
        // Template storage can contain values written before the editor validated them.
        guard (1...255).contains(signature.numerator),
              [1, 2, 4, 8, 16].contains(signature.denominator) else { return commonTime }
        return signature
    }

    private static func timeSignatureEvent(_ input: TimeSignature) -> [UInt8] {
        let signature = normalizedTimeSignature(input)
        let denominator = signature.denominator
        return [0xFF, 0x58, 0x04, UInt8(signature.numerator),
                UInt8(denominator.trailingZeroBitCount), UInt8(96 / denominator), 8]
    }

    // MARK: - Meta event helper

    /// delta=0 のメタイベントバイト列を生成する (FF type len text…)
    private static func metaEvent(type: UInt8, text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        return [0x00, 0xFF, type] + vlq(UInt32(bytes.count)) + bytes
    }

    // MARK: - MIDI event → bytes

    private static func midiBytes(for event: MIDIEvent) -> [UInt8] {
        switch event {
        case .noteOn(let ch, let note, let vel):
            return [0x90 | (ch & 0x0F), note & 0x7F, vel & 0x7F]
        case .noteOff(let ch, let note):
            return [0x80 | (ch & 0x0F), note & 0x7F, 0x00]
        case .controlChange(let ch, let cc, let val):
            return [0xB0 | (ch & 0x0F), cc & 0x7F, val & 0x7F]
        case .pitchBend(let ch, let val):
            // LSB first, then MSB (MIDI spec)
            return [0xE0 | (ch & 0x0F), UInt8(val & 0x7F), UInt8((val >> 7) & 0x7F)]
        case .aftertouch(let ch, let pressure):
            return [0xD0 | (ch & 0x0F), pressure & 0x7F]
        case .programChange(let ch, let prog):
            return [0xC0 | (ch & 0x0F), prog & 0x7F]
        }
    }

    // MARK: - VLQ (variable-length quantity)

    static func vlq(_ value: UInt32) -> [UInt8] {
        guard value > 0 else { return [0x00] }
        var bytes: [UInt8] = []
        var v = value
        bytes.append(UInt8(v & 0x7F))
        v >>= 7
        while v > 0 {
            bytes.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        return bytes.reversed()
    }

    // MARK: - Helpers

    private static func bigEndian16(_ v: UInt16) -> [UInt8] {
        [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    private static func bigEndian32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF),
         UInt8((v >> 8) & 0xFF),  UInt8(v & 0xFF)]
    }

    static func savesDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/Impromptu")
    }

    private static func dateString(from date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyMMdd_HHmmss"
        return fmt.string(from: date)
    }
}

// Data += [UInt8] convenience
private func += (lhs: inout Data, rhs: [UInt8]) { lhs.append(contentsOf: rhs) }
