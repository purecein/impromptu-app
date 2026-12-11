import Foundation
import OSLog

/// SMF Format 0 파일의 파싱 결과.
struct TickedMIDIEvent {
    let event: MIDIEvent
    let absoluteTick: UInt32
}

struct MIDIParseResult {
    let bpm: Int
    let timeSignature: TimeSignature
    let trackRange: Range<Int>
    // Status through payload, excluding the preceding delta.
    let firstTimeSignatureRange: Range<Int>?
    let firstTimeSignaturePayload: Range<Int>?
    let tempoPayloads: [Range<Int>]
    let ppqn: UInt16
    let durationSeconds: TimeInterval
    let tickEvents: [TickedMIDIEvent]
    let scheduledEvents: [ScheduledMIDIEvent]   // 재생 스케줄링용 나노초 오프셋
    /// Meta 0x03 — 트랙 이름. 없으면 빈 문자열.
    let trackName: String
    /// Meta 0x04 — 저장 당시 프리셋 이름. 없으면 빈 문자열.
    let instrumentName: String
    /// Meta 0x01 — 현재 또는 v1 사운드폰트 태그. 없으면 빈 문자열.
    let soundFontTag: String
}

enum MIDIFileReader {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Impromptu", category: "MIDIFileReader")
    enum ParseError: Error {
        case invalidHeader
        case unsupportedFormat
        case truncated
        case invalidEvent
    }

    // MARK: - Public API

    static func parse(url: URL) throws -> MIDIParseResult {
        let data = try Data(contentsOf: url)
        return try parse(data: data)
    }

    static func parse(data: Data, forEditing: Bool = false) throws -> MIDIParseResult {
        var pos = 0

        // ── MThd ─────────────────────────────────────────────────────────────
        guard data.count >= 14 else { throw ParseError.invalidHeader }
        guard data[pos..<pos+4] == Data([0x4D, 0x54, 0x68, 0x64]) else {
            throw ParseError.invalidHeader
        }
        pos += 4
        let headerLen = readU32(data, at: pos); pos += 4
        guard headerLen >= 6 else { throw ParseError.invalidHeader }
        let format = readU16(data, at: pos); pos += 2
        let trackCount = readU16(data, at: pos); pos += 2
        let ppqn   = readU16(data, at: pos);  pos += 2
        pos += Int(headerLen) - 6             // skip extra header bytes

        guard format == 0,
              !forEditing || (trackCount == 1 && (1...0x7FFF).contains(ppqn)) else {
            throw ParseError.unsupportedFormat
        }

        // ── MTrk ─────────────────────────────────────────────────────────────
        guard pos + 8 <= data.count else { throw ParseError.truncated }
        guard data[pos..<pos+4] == Data([0x4D, 0x54, 0x72, 0x6B]) else {
            throw ParseError.invalidHeader
        }
        pos += 4
        let trackLen = readU32(data, at: pos); pos += 4
        let trackStart = pos
        let trackEnd = pos + Int(trackLen)
        guard trackEnd <= data.count, !forEditing || trackEnd == data.count else {
            throw ParseError.truncated
        }

        // ── Event loop ───────────────────────────────────────────────────────
        var tickEvents: [TickedMIDIEvent] = []
        var tempoMicros: UInt32 = 500_000   // 120 BPM
        var absoluteTick: UInt32 = 0
        var runningStatus: UInt8 = 0
        var trackName = ""
        var instrumentName = ""
        var soundFontTag   = ""
        var timeSignature = MIDIFileWriter.commonTime
        var firstTimeSignatureRange: Range<Int>?
        var firstTimeSignaturePayload: Range<Int>?
        var tempoPayloads: [Range<Int>] = []
        var ignoredTimeSignatures = 0
        var didReadEndOfTrack = false

        while pos < trackEnd {
            // VLQ delta time
            let (delta, p1) = try readVLQ(data, at: pos, limit: trackEnd, strict: forEditing)
            pos = p1
            absoluteTick &+= delta

            guard pos < trackEnd else {
                if forEditing { throw ParseError.truncated }
                break
            }
            var statusByte = data[pos]

            if statusByte & 0x80 == 0 {
                // Data byte → running status (don't consume)
                statusByte = runningStatus
            } else {
                pos += 1
                // Keep legacy playback tolerant of running status across non-channel events.
                if statusByte < 0xF0 {
                    runningStatus = statusByte
                } else if forEditing {
                    runningStatus = 0
                }
            }

            let msgType = statusByte & 0xF0
            let ch      = statusByte & 0x0F

            if statusByte == 0xFF {
                // ── Meta event ───────────────────────────────────────────────
                guard pos < trackEnd else {
                    if forEditing { throw ParseError.truncated }
                    break
                }
                let metaStart = pos - 1
                let metaType = data[pos]; pos += 1
                let (metaLen, p2) = try readVLQ(data, at: pos, limit: trackEnd, strict: forEditing)
                pos = p2
                let metaEnd = pos + Int(metaLen)
                if forEditing {
                    guard metaEnd <= trackEnd else { throw ParseError.truncated }
                    if (metaType == 0x51 && metaLen != 3) || (metaType == 0x58 && metaLen != 4) {
                        throw ParseError.invalidEvent
                    }
                    if metaType == 0x2F {
                        guard metaLen == 0, pos == metaStart + 3, metaEnd == trackEnd else {
                            throw ParseError.invalidEvent
                        }
                        didReadEndOfTrack = true
                    }
                }
                switch metaType {
                case 0x51 where metaLen == 3 && metaEnd <= trackEnd:
                    // Tempo
                    tempoMicros = (UInt32(data[pos]) << 16)
                                | (UInt32(data[pos+1]) << 8)
                                |  UInt32(data[pos+2])
                    if forEditing { tempoPayloads.append(pos..<metaEnd) }
                case 0x58:
                    guard metaEnd <= trackEnd else { throw ParseError.truncated }
                    if firstTimeSignatureRange != nil {
                        ignoredTimeSignatures += 1
                    } else {
                        firstTimeSignatureRange = metaStart..<metaEnd
                        firstTimeSignaturePayload = pos..<metaEnd
                        if metaLen == 4, data[pos] > 0, data[pos + 1] <= 4 {
                            timeSignature = TimeSignature(numerator: Int(data[pos]),
                                                          denominator: 1 << Int(data[pos + 1]))
                        } else {
                            logger.warning("Invalid or unsupported initial time signature. Using 4/4.")
                        }
                    }
                case 0x03 where metaEnd <= trackEnd:
                    trackName = String(bytes: data[pos..<metaEnd], encoding: .utf8) ?? ""
                case 0x04 where metaEnd <= trackEnd:
                    // Instrument Name
                    instrumentName = String(bytes: data[pos..<metaEnd], encoding: .utf8) ?? ""
                case 0x01 where metaEnd <= trackEnd:
                    let text = String(bytes: data[pos..<metaEnd], encoding: .utf8) ?? ""
                    if text.hasPrefix("SF2:") || text == "DLS:System" { soundFontTag = text }
                default:
                    break
                }
                pos = metaEnd

            } else if statusByte == 0xF0 || statusByte == 0xF7 {
                // ── SysEx ────────────────────────────────────────────────────
                let (sysexLen, p2) = try readVLQ(data, at: pos, limit: trackEnd, strict: forEditing)
                pos = p2 + Int(sysexLen)
                if forEditing, pos > trackEnd { throw ParseError.truncated }

            } else {
                // ── Channel messages ─────────────────────────────────────────
                if forEditing {
                    guard (0x80..<0xF0).contains(statusByte) else { throw ParseError.invalidEvent }
                    let length = (msgType == 0xC0 || msgType == 0xD0) ? 1 : 2
                    guard pos + length <= trackEnd else { throw ParseError.truncated }
                    guard data[pos..<(pos + length)].allSatisfy({ $0 < 0x80 }) else {
                        throw ParseError.invalidEvent
                    }
                }
                switch msgType {
                case 0x80:  // Note Off
                    guard pos + 1 < trackEnd else { pos = trackEnd; break }
                    let note = data[pos]; pos += 1
                    _        = data[pos]; pos += 1   // velocity
                    tickEvents.append(.init(
                        event: .noteOff(channel: ch, note: note),
                        absoluteTick: absoluteTick))

                case 0x90:  // Note On
                    guard pos + 1 < trackEnd else { pos = trackEnd; break }
                    let note = data[pos]; pos += 1
                    let vel  = data[pos]; pos += 1
                    let evt: MIDIEvent = vel == 0
                        ? .noteOff(channel: ch, note: note)
                        : .noteOn(channel: ch, note: note, velocity: vel)
                    tickEvents.append(.init(event: evt, absoluteTick: absoluteTick))

                case 0xA0:  // Polyphonic Key Pressure (skip)
                    guard pos + 1 < trackEnd else { pos = trackEnd; break }
                    pos += 2

                case 0xB0:  // Control Change
                    guard pos + 1 < trackEnd else { pos = trackEnd; break }
                    let cc  = data[pos]; pos += 1
                    let val = data[pos]; pos += 1
                    tickEvents.append(.init(
                        event: .controlChange(channel: ch, controller: cc, value: val),
                        absoluteTick: absoluteTick))

                case 0xC0:  // Program Change
                    guard pos < trackEnd else { pos = trackEnd; break }
                    let prog = data[pos]; pos += 1
                    tickEvents.append(.init(
                        event: .programChange(channel: ch, program: prog),
                        absoluteTick: absoluteTick))

                case 0xD0:  // Channel Pressure
                    guard pos < trackEnd else { pos = trackEnd; break }
                    let pressure = data[pos]; pos += 1
                    tickEvents.append(.init(
                        event: .aftertouch(channel: ch, pressure: pressure),
                        absoluteTick: absoluteTick))

                case 0xE0:  // Pitch Bend
                    guard pos + 1 < trackEnd else { pos = trackEnd; break }
                    let lsb = data[pos]; pos += 1
                    let msb = data[pos]; pos += 1
                    let val = UInt16(lsb) | (UInt16(msb) << 7)
                    tickEvents.append(.init(
                        event: .pitchBend(channel: ch, value: val),
                        absoluteTick: absoluteTick))

                default:
                    break
                }
            }
        }

        if forEditing, !didReadEndOfTrack { throw ParseError.invalidEvent }

        if ignoredTimeSignatures > 0 {
            logger.notice("Ignored \(ignoredTimeSignatures, privacy: .public) subsequent MIDI time signature events.")
        }

        // ── Tick → nanoseconds ───────────────────────────────────────────────
        let nsPerTick = Double(tempoMicros) * 1_000.0 / Double(max(ppqn, 1))
        let scheduledEvents = tickEvents.map { te in
            ScheduledMIDIEvent(
                event: te.event,
                timeNanoseconds: UInt64(Double(te.absoluteTick) * nsPerTick)
            )
        }
        let maxTick = tickEvents.map(\.absoluteTick).max() ?? 0
        let durationSeconds = Double(maxTick) * nsPerTick / 1_000_000_000.0
        let bpm = Int((60_000_000 + tempoMicros / 2) / max(tempoMicros, 1))  // rounded

        return MIDIParseResult(
            bpm: max(1, bpm),
            timeSignature: timeSignature,
            trackRange: trackStart..<trackEnd,
            firstTimeSignatureRange: firstTimeSignatureRange,
            firstTimeSignaturePayload: firstTimeSignaturePayload,
            tempoPayloads: tempoPayloads,
            ppqn: ppqn,
            durationSeconds: durationSeconds,
            tickEvents: tickEvents,
            scheduledEvents: scheduledEvents,
            trackName: trackName,
            instrumentName: instrumentName,
            soundFontTag:   soundFontTag
        )
    }

    // MARK: - Helpers

    private static func readU32(_ data: Data, at i: Int) -> UInt32 {
        (UInt32(data[i]) << 24) | (UInt32(data[i+1]) << 16)
        | (UInt32(data[i+2]) << 8) | UInt32(data[i+3])
    }

    private static func readU16(_ data: Data, at i: Int) -> UInt16 {
        (UInt16(data[i]) << 8) | UInt16(data[i+1])
    }

    private static func readVLQ(_ data: Data, at offset: Int, limit: Int, strict: Bool) throws -> (UInt32, Int) {
        var value: UInt32 = 0
        var pos = offset
        while pos < limit {
            let byte = data[pos]; pos += 1
            value = (value << 7) | UInt32(byte & 0x7F)
            if byte & 0x80 == 0 { return (value, pos) }
            if strict, pos - offset == 4 { throw ParseError.invalidEvent }
        }
        if strict { throw ParseError.truncated }
        return (value, pos)
    }
}

