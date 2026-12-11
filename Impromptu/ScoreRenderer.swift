import Foundation

extension TimeSignature {
    var normalizedForScore: TimeSignature {
        guard numerator > 0, denominator > 0, denominator.nonzeroBitCount == 1,
              ScoreRenderer.measureTicks(self) > 0 else {
            return MIDIFileWriter.commonTime
        }
        return self
    }
}

/// MIDI tick 이벤트 배열을 VexFlow 4 렌더링용 JSON 문자열로 변환하는 네임스페이스.
///
/// 가정:
///   - PPQN = 480 (MIDIFileWriter 고정값과 일치)
///   - 클레프: 기본 표시는 높은음자리표, 정리 표시는 높은음자리표와 낮은음자리표
///
/// 처리 순서:
///   1. noteOn/noteOff 쌍 → RawNote 추출
///   2. 원시 tick 공간에서 화음 묶기 (양자화 이전, ≤30 tick 임계값)
///   3. 화음 그룹 단위로 양자화 (onset → 16분음표 그리드, duration → 가장 가까운 표준 길이)
///   4. 박자표에 따른 소절 단위 분할 + 쉼표 삽입
///   5. MIDI 번호 → VexFlow key ("c/4", "c#/4" …)
///   6. JSON 직렬화
///
/// 마디 경계의 지속음과 겹치는 음표는 별도 성부에서 렌더링한다.
enum ScoreRenderer {

    // MARK: - Constants

    /// 화음 감지 임계값 (raw tick). 480 PPQN/120 BPM 기준 ≈ 31 ms.
    /// 사람이 연주한 화음의 타이밍 차이를 흡수하되, 빠른 패시지 음표(≥120 ticks)와 구분.
    private static let chordThresholdTicks: UInt32 = 30

    static let ppqn:                     UInt32 = 480
    private static let quantizeGridTicks: UInt32 = 120   // 16th note

    // MARK: - Duration table

    struct Dur {
        let ticks: UInt32
        let base:  String   // VexFlow 기본 문자열: "w","h","q","8","16"
        let dots:  Int      // 0 또는 1
    }

    /// 길이 내림차순 — greedy 쉼표 채우기에서 가장 큰 값부터 시도
    private static let table: [Dur] = [
        Dur(ticks: 1920, base: "w",  dots: 0),
        Dur(ticks: 1440, base: "h",  dots: 1),
        Dur(ticks:  960, base: "h",  dots: 0),
        Dur(ticks:  720, base: "q",  dots: 1),
        Dur(ticks:  480, base: "q",  dots: 0),
        Dur(ticks:  360, base: "8",  dots: 1),
        Dur(ticks:  240, base: "8",  dots: 0),
        Dur(ticks:  120, base: "16", dots: 0),
    ]

    // MARK: - JSON data model (Encodable)

    private struct ScoreJSON: Encodable {
        let bpm:      Int
        let timeSignature: TimeSignature
        let measures: [Measure]
        var bassMeasures: [Measure]? = nil

        struct Measure: Encodable {
            let notes: [NoteSlot]
            var additionalVoices: [[NoteSlot]]? = nil
        }

        struct NoteSlot: Encodable {
            let keys:        [String]
            let duration:    String    // VexFlow 기본 + "r" 접미사(쉼표) 예: "q", "qr"
            let dots:        Int
            let isRest:      Bool
            let accidentals: [String?] // nil → 임시표 없음
            var pending: Bool? = nil
            var ghost: Bool? = nil
            var tickOverride: UInt32? = nil
            var tieIn: Int? = nil
            var tieOut: Int? = nil
        }
    }

    // MARK: - Public API

    struct QuantizedScore {
        let bpm: Int
        let timeSignature: TimeSignature
        let segments: [[Int: [Segment]]]
    }

    /// TickedMIDIEvent 배열과 BPM으로 VexFlow JSON 문자열 반환.
    /// 파싱/인코딩 실패 시 빈 measures JSON 반환.
    static func buildJSON(
        events: [TickedMIDIEvent], bpm: Int, timeSignature input: TimeSignature = MIDIFileWriter.commonTime
    ) -> String {
        let score = quantizedScore(events: events, bpm: bpm, timeSignature: input)
        return buildJSON(for: score)
    }

    static func buildJSON(for score: QuantizedScore, bass: QuantizedScore? = nil) -> String {
        let barTicks = measureTicks(score.timeSignature)
        let measures = (bass != nil && score.segments.isEmpty ? [[:]] : score.segments)
            .map { encodeMeasure($0, barTicks: barTicks) }
        let bassMeasures = bass.map { score in
            (score.segments.isEmpty ? [[:]] : score.segments).map { encodeMeasure($0, barTicks: barTicks) }
        }
        return encode(ScoreJSON(bpm: score.bpm, timeSignature: score.timeSignature,
                                measures: measures, bassMeasures: bassMeasures))
    }

    static func quantizedScore(
        events: [TickedMIDIEvent], bpm: Int, timeSignature input: TimeSignature
    ) -> QuantizedScore {
        let timeSignature = input.normalizedForScore
        let ticksPerMeasure = measureTicks(timeSignature)
        let raw      = extractNotes(from: events)
        let chords   = groupChords(from: raw)       // 양자화 이전 화음 묶기
        let qChords  = quantizeGroups(chords)       // 그룹 단위 양자화
        let spans = clippingRepeatedPitches(qChords.map { group in
            let start = UInt64(group.start)
            return NoteSpan(start: start, end: start + UInt64(group.dur),
                            pitches: group.notes.sorted(), pending: false)
        }, step: UInt64(quantizeGridTicks))
        let segments = splitAtBarlines(spans, barTicks: ticksPerMeasure)
        return QuantizedScore(bpm: bpm, timeSignature: timeSignature, segments: segments)
    }

    static func cleanedStaves(from file: MIDIParseResult, grid: ScoreCleanup.Grid) -> [ScoreCleanup.Hand: QuantizedScore]? {
        let sourcePPQN = UInt32(file.ppqn)
        guard supportsCleanup(ppqn: file.ppqn) else { return nil }
        var notes = extractNotes(from: file.tickEvents, minimumDuration: 1)
        if sourcePPQN != ppqn {
            let divisor = UInt64(sourcePPQN)
            func normalized(_ ticks: UInt32) -> UInt32 {
                UInt32(clamping: (UInt64(ticks) * UInt64(ppqn) + divisor / 2) / divisor)
            }
            notes = notes.map {
                .init(startTick: normalized($0.startTick), duration: max(1, normalized($0.duration)),
                      midiNote: $0.midiNote)
            }
        }
        guard let cleaned = ScoreCleanup.clean(notes: notes, timeSignature: file.timeSignature,
                                               ppqn: ppqn, grid: grid) else { return nil }
        if cleaned.notes.count == notes.count {
            return quantizedScore(cleaned: cleaned, bpm: file.bpm)
        }
        // Cleanup supplies the hand for each snapped onset and pitch. Keep each
        // original attack when several attacks snap to that same onset and pitch.
        let step: UInt64
        switch grid {
        case .quarter: step = UInt64(ppqn)
        case .eighth: step = UInt64(ppqn) / 2
        case .sixteenth: step = UInt64(ppqn) / 4
        }
        func snap(_ ticks: UInt32) -> UInt64 {
            (UInt64(ticks) + step / 2) / step * step
        }
        let hands = Dictionary(grouping: cleaned.notes, by: \.startTick).mapValues {
            Dictionary(uniqueKeysWithValues: $0.map { ($0.midiNote, $0.hand) })
        }
        let attacks = notes.sorted { $0.startTick < $1.startTick }.map { note in
            let start = snap(note.startTick)
            return NoteSpan(start: start, end: start + max(step, snap(note.duration)),
                            pitches: [note.midiNote], pending: false)
        }
        let clipped = clippingRepeatedPitches(attacks, step: step)
        let preserved = clipped.compactMap { span -> ScoreCleanup.Note? in
            let pitch = span.pitches[0]
            guard let hand = hands[span.start]?[pitch] else { return nil }
            return .init(startTick: span.start, duration: span.end - span.start, midiNote: pitch, hand: hand)
        }
        return quantizedScore(cleaned: .init(notes: preserved, timeSignature: cleaned.timeSignature,
                                             ppqn: cleaned.ppqn), bpm: file.bpm)
    }

    static func supportsCleanup(ppqn: UInt16) -> Bool {
        // A high bit in the SMF division field denotes timecode instead of PPQN.
        ppqn > 0 && ppqn < 0x8000
    }

    /// Prepares each staff for the existing duration and tie encoding path. The
    /// cleaned timing is already on its selected grid and is retained in the spans.
    static func quantizedScore(cleaned: ScoreCleanup.Result, bpm: Int) -> [ScoreCleanup.Hand: QuantizedScore]? {
        guard cleaned.ppqn == ppqn else { return nil }
        let timeSignature = cleaned.timeSignature.normalizedForScore
        let barTicks = measureTicks(timeSignature)
        let notesByHand = Dictionary(grouping: cleaned.notes, by: \.hand)
        let lastEnd = cleaned.notes.lazy.map { $0.startTick + $0.duration }.max()

        return Dictionary(uniqueKeysWithValues: ScoreCleanup.Hand.allCases.map { hand in
            let chords = Dictionary(grouping: notesByHand[hand] ?? []) { note in
                note.startTick..<(note.startTick + note.duration)
            }
            let spans = chords.flatMap { timing, notes -> [NoteSpan] in
                // Put a second attack of the same pitch in another voice.
                let byPitch = Dictionary(grouping: notes, by: \.midiNote)
                let voiceCount = byPitch.values.map(\.count).max() ?? 0
                return (0..<voiceCount).map { voice in
                    let pitches = byPitch.compactMap { pitch, attacks in
                        voice < attacks.count ? pitch : nil
                    }.sorted()
                    return NoteSpan(start: timing.lowerBound, end: timing.upperBound,
                                    pitches: pitches, pending: false)
                }
            }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            let segments = splitAtBarlines(spans, barTicks: barTicks, through: lastEnd)
            return (hand, QuantizedScore(bpm: bpm, timeSignature: timeSignature, segments: segments))
        })
    }

    private static func encode(_ scoreObj: ScoreJSON) -> String {
        let encoder  = JSONEncoder()
        guard let data = try? encoder.encode(scoreObj),
              let str  = String(data: data, encoding: .utf8) else {
            return "{\"bpm\":\(scoreObj.bpm),\"measures\":[]}"
        }
        return str
    }

    // MARK: - Step 1: Note pair extraction

    struct RawNote: Equatable {
        let startTick: UInt32
        let duration:  UInt32
        let midiNote:  UInt8
    }

    private struct NoteKey: Hashable {
        let channel: UInt8
        let pitch: UInt8
    }

    static func extractNotes(from events: [TickedMIDIEvent], minimumDuration: UInt32 = quantizeGridTicks) -> [RawNote] {
        var pending: [NoteKey: ArraySlice<UInt32>] = [:]
        var result:  [RawNote]       = []
        var lastTick: UInt32 = 0

        for e in events {
            lastTick = max(lastTick, e.absoluteTick)
            switch e.event {
            case .noteOn(let channel, let note, let vel) where vel > 0:
                pending[NoteKey(channel: channel, pitch: note), default: []].append(e.absoluteTick)

            case .noteOn(let channel, let note, _), .noteOff(let channel, let note):
                let key = NoteKey(channel: channel, pitch: note)
                if let start = pending[key]?.popFirst() {
                    if pending[key]?.isEmpty == true { pending.removeValue(forKey: key) }
                    let dur = e.absoluteTick > start
                        ? max(e.absoluteTick - start, minimumDuration)
                        : minimumDuration
                    result.append(RawNote(startTick: start, duration: dur, midiNote: note))
                }

            default:
                break
            }
        }

        for (key, starts) in pending {
            for start in starts {
                result.append(RawNote(startTick: start, duration: lastTick - start, midiNote: key.pitch))
            }
        }

        return result.sorted { $0.startTick < $1.startTick }
    }

    // MARK: - Step 2: Chord grouping (raw tick space, BEFORE quantization)
    //
    // 핵심: 양자화 이전에 화음을 묶어야 한다.
    // 양자화 후 모든 onset이 120의 배수가 되면 ≤20 tick 임계값이 무용해진다.
    // 예) 55 tick → 0, 65 tick → 120 (실제 10 tick 차이인데 양자화 후 120 차이)
    //
    // 정렬된 notes에 대해 sliding window 방식 적용:
    // 마지막 그룹의 start tick 기준으로 ≤chordThresholdTicks 이면 같은 화음.

    struct RawChordGroup {
        let start:   UInt32
        let maxDur:  UInt32
        let notes:   [UInt8]
        var pending = false
    }

    private static func groupChords(from notes: [RawNote]) -> [RawChordGroup] {
        var groups: [RawChordGroup] = []
        for raw in notes {   // notes는 startTick 오름차순 정렬
            if var last = groups.last,
               raw.startTick - last.start <= chordThresholdTicks,
               !last.notes.contains(raw.midiNote) {
                // 마지막 그룹과 합치기
                last = RawChordGroup(
                    start:  last.start,
                    maxDur: max(last.maxDur, raw.duration),
                    notes:  last.notes + [raw.midiNote]
                )
                groups[groups.count - 1] = last
            } else {
                groups.append(RawChordGroup(start: raw.startTick,
                                            maxDur: raw.duration,
                                            notes:  [raw.midiNote]))
            }
        }
        return groups
    }

    // MARK: - Step 3: Quantization helpers

    private static func quantizeTick(_ t: UInt32) -> UInt32 {
        ((t + quantizeGridTicks / 2) / quantizeGridTicks) * quantizeGridTicks
    }

    /// 주어진 tick 수에 가장 가까운 Dur 반환 (table 비어있으면 16분음표)
    private static func nearestDur(_ ticks: UInt32) -> Dur {
        table.min(by: { abs(Int($0.ticks) - Int(ticks)) < abs(Int($1.ticks) - Int(ticks)) })
            ?? table.last!
    }

    static func duration(atMost ticks: UInt32) -> Dur? {
        table.first { $0.ticks <= ticks }
    }

    private struct QuantizedGroup {
        let start: UInt32
        let dur:   UInt32
        let notes: [UInt8]
        var pending = false
    }

    private static func quantizeGroups(_ groups: [RawChordGroup]) -> [QuantizedGroup] {
        groups
            .map { g in
                QuantizedGroup(
                    start: quantizeTick(g.start),
                    dur:   nearestDur(g.maxDur).ticks,
                    notes: g.notes,
                    pending: g.pending
                )
            }
            .sorted { $0.start < $1.start }
    }

    private static func clippingRepeatedPitches(_ spans: [NoteSpan], step: UInt64) -> [NoteSpan] {
        var nextStart: [UInt8: UInt64] = [:]
        var clipped: [NoteSpan] = []
        for span in spans.reversed() {
            let byEnd = Dictionary(grouping: span.pitches) { pitch in
                let end = min(span.end, nextStart[pitch] ?? span.end)
                nextStart[pitch] = span.start
                return max(span.start + step, end)
            }
            for (end, pitches) in byEnd.sorted(by: { $0.key > $1.key }) {
                clipped.append(NoteSpan(start: span.start, end: end, pitches: pitches, pending: false))
            }
        }
        return Array(clipped.reversed())
    }

    /// Live groups are already formed in elapsed time. Extra voices retain overlaps and
    /// different onsets that round to the same grid position.
    static func measureTicks(_ meter: TimeSignature) -> UInt32 {
        guard let numerator = UInt32(exactly: meter.numerator),
              let denominator = UInt64(exactly: meter.denominator), denominator > 0 else { return 0 }
        let ticks = UInt64(numerator) * 4 * UInt64(ppqn) / denominator
        return UInt32(exactly: ticks) ?? 0
    }

    static func measureIndex(at tick: UInt32, measureTicks: UInt32) -> Int {
        Int(quantizeTick(tick) / measureTicks)
    }

    static func buildLiveJSON(groups: [RawChordGroup], bpm: Int, timeSignature input: TimeSignature,
                              limit: Int?, afterEvictedMeasure: Int? = nil) -> String {
        let timeSignature = input.normalizedForScore
        let ticksPerMeasure = measureTicks(timeSignature)
        let quantized = quantizeGroups(groups)
        guard let last = quantized.last else {
            return encode(ScoreJSON(bpm: bpm, timeSignature: timeSignature,
                                    measures: [ScoreJSON.Measure(notes: [])]))
        }
        let bar = UInt64(ticksPerMeasure)
        let spans = quantized.map { group in
            let start = UInt64(group.start)
            let duration = group.pending ? min(UInt64(group.dur), bar - start % bar) : UInt64(group.dur)
            return NoteSpan(start: start, end: start + duration, pitches: group.notes, pending: group.pending)
        }
        let lastEnd = spans.lazy.map(\.end).max() ?? UInt64(last.start) + 1
        let lastMeasure = Int((lastEnd - 1) / bar)
        let firstMeasure = max(limit.map { max(0, lastMeasure + 1 - max(1, $0)) } ?? 0,
                               min(Int(last.start / ticksPerMeasure), (afterEvictedMeasure ?? -1) + 1))
        let measures = splitAtBarlines(spans, barTicks: ticksPerMeasure, firstMeasure: firstMeasure, through: lastEnd)
        return encode(ScoreJSON(bpm: bpm, timeSignature: timeSignature,
                                measures: measures.map { encodeMeasure($0, barTicks: ticksPerMeasure) }))
    }

    // MARK: - Step 4: Shared measure splitting and voice assignment

    private struct NoteSpan {
        let start: UInt64
        let end: UInt64
        let pitches: [UInt8]
        let pending: Bool
    }

    struct Segment {
        let offset: UInt32
        let ticks: UInt32
        let pitches: [UInt8]
        let pending: Bool
        let tieID: Int
        let tieFromPrevious: Bool
        let tieToNext: Bool
    }

    private static func splitAtBarlines(
        _ spans: [NoteSpan], barTicks: UInt32, firstMeasure: Int = 0, through: UInt64? = nil
    ) -> [[Int: [Segment]]] {
        guard let lastEnd = through ?? spans.map(\.end).max() else { return [] }
        let bar = UInt64(barTicks)
        let firstTick = UInt64(firstMeasure) * bar
        let count = Int((lastEnd - 1) / bar) + 1 - firstMeasure
        var measures = Array(repeating: [Int: [Segment]](), count: count)
        var voiceEnds: [UInt64] = []
        for (id, span) in spans.enumerated() where span.end > firstTick {
            let voice = voiceEnds.firstIndex { $0 <= span.start } ?? voiceEnds.count
            if voice == voiceEnds.count {
                voiceEnds.append(span.end)
            } else {
                voiceEnds[voice] = span.end
            }

            var start = max(span.start, firstTick)
            while start < span.end {
                let offset = start % bar
                let ticks = min(bar - offset, span.end - start)
                let end = start + ticks
                measures[Int(start / bar) - firstMeasure][voice, default: []].append(Segment(
                    offset: UInt32(offset), ticks: UInt32(ticks), pitches: span.pitches,
                    pending: span.pending, tieID: id, tieFromPrevious: start > span.start,
                    tieToNext: end < span.end
                ))
                start = end
            }
        }
        return measures
    }

    // MARK: - Step 5: MIDI note → VexFlow key

    // pitch class → (VexFlow key 이름, 임시표 기호 또는 nil)
    //
    // VexFlow 저수준 API에서 key 이름은 반음계적 staff 위치를 결정하고,
    // Accidental 모디파이어는 임시표 기호를 화면에 표시한다. 둘 다 필요.
    // 예: C#4 → key="c#/4" + addModifier(Accidental('#'))
    private static let pcInfo: [(step: String, acc: String?)] = [
        ("c", nil), ("c", "#"), ("d", nil), ("d", "#"), ("e", nil),
        ("f", nil), ("f", "#"), ("g", nil), ("g", "#"), ("a", nil), ("a", "#"), ("b", nil)
    ]

    static func pitch(_ midi: UInt8) -> (step: String, acc: String?, octave: Int) {
        let spelling = pcInfo[Int(midi) % 12]
        let octave = Int(midi) / 12 - 1
        return (spelling.step, spelling.acc, octave)
    }

    private static func vfKey(_ midi: UInt8) -> (key: String, acc: String?) {
        let pitch = pitch(midi)
        return ("\(pitch.step)\(pitch.acc ?? "")/\(pitch.octave)", pitch.acc)
    }

    // MARK: - Step 6: Encode to ScoreJSON.Measure

    private static func encodeMeasure(_ segments: [Int: [Segment]], barTicks: UInt32) -> ScoreJSON.Measure {
        func rhythm(_ ticks: UInt32, segment: Segment? = nil, ghost: Bool = false) -> [ScoreJSON.NoteSlot] {
            var remaining = ticks
            var slots: [ScoreJSON.NoteSlot] = []
            let pitches = segment?.pitches.map(vfKey) ?? []
            while remaining > 0 {
                let exact = duration(atMost: remaining)
                let glyph = exact ?? table.last!
                let length = exact?.ticks ?? remaining
                let rest = segment == nil
                slots.append(ScoreJSON.NoteSlot(
                    keys: rest ? ["b/4"] : pitches.map(\.key),
                    duration: glyph.base + (rest ? "r" : ""), dots: glyph.dots,
                    isRest: rest, accidentals: rest ? [nil] : pitches.map(\.acc),
                    pending: segment?.pending == true ? true : nil, ghost: ghost ? true : nil,
                    tickOverride: exact == nil ? length : nil,
                    tieIn: segment?.tieFromPrevious == true || remaining < ticks ? segment?.tieID : nil,
                    tieOut: segment?.tieToNext == true || length < remaining ? segment?.tieID : nil
                ))
                remaining -= length
            }
            return slots
        }

        func voice(_ index: Int) -> [ScoreJSON.NoteSlot] {
            var cursor: UInt32 = 0
            var notes: [ScoreJSON.NoteSlot] = []
            for segment in segments[index] ?? [] {
                notes += rhythm(segment.offset - cursor, ghost: index > 0)
                notes += rhythm(segment.ticks, segment: segment)
                cursor = segment.offset + segment.ticks
            }
            if index == 0 { notes += rhythm(barTicks - cursor) }
            return notes
        }

        let extra = segments.keys.sorted().filter { $0 > 0 }.map(voice)
        return ScoreJSON.Measure(notes: voice(0), additionalVoices: extra.isEmpty ? nil : extra)
    }
}
