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
///   - 클레프: 트레블 고정
///
/// 처리 순서:
///   1. noteOn/noteOff 쌍 → RawNote 추출
///   2. 원시 tick 공간에서 화음 묶기 (양자화 이전, ≤30 tick 임계값)
///   3. 화음 그룹 단위로 양자화 (onset → 16분음표 그리드, duration → 가장 가까운 표준 길이)
///   4. 박자표에 따른 소절 단위 분할 + 쉼표 삽입 (겹치는 음표 건너뜀)
///   5. MIDI 번호 → VexFlow key ("c/4", "c#/4" …)
///   6. JSON 직렬화
///
/// 한계 (v1):
///   - 소절 경계를 넘는 음표는 시작 소절에만 표시 (타이 미구현)
///   - 겹치는 음표(이미 진행된 cursor 이전에 시작하는 음표)는 건너뜀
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
        }
    }

    // MARK: - Public API

    struct QuantizedScore {
        let bpm: Int
        let timeSignature: TimeSignature
        let measures: [[BeatSlot]]
    }

    /// TickedMIDIEvent 배열과 BPM으로 VexFlow JSON 문자열 반환.
    /// 파싱/인코딩 실패 시 빈 measures JSON 반환.
    static func buildJSON(
        events: [TickedMIDIEvent], bpm: Int, timeSignature input: TimeSignature = MIDIFileWriter.commonTime
    ) -> String {
        let score = quantizedScore(events: events, bpm: bpm, timeSignature: input)
        return encode(ScoreJSON(bpm: score.bpm, timeSignature: score.timeSignature,
                                measures: score.measures.map(encodeMeasure)))
    }

    static func quantizedScore(
        events: [TickedMIDIEvent], bpm: Int, timeSignature input: TimeSignature
    ) -> QuantizedScore {
        let timeSignature = input.normalizedForScore
        let ticksPerMeasure = measureTicks(timeSignature)
        let raw      = extractNotes(from: events)
        let chords   = groupChords(from: raw)       // 양자화 이전 화음 묶기
        let qChords  = quantizeGroups(chords)       // 그룹 단위 양자화
        let measures = buildMeasures(from: qChords, ticksPerMeasure: ticksPerMeasure)

        return QuantizedScore(bpm: bpm, timeSignature: timeSignature, measures: measures)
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

    private struct RawNote {
        let startTick: UInt32
        let duration:  UInt32
        let midiNote:  UInt8
    }

    private static func extractNotes(from events: [TickedMIDIEvent]) -> [RawNote] {
        var pending: [UInt8: UInt32] = [:]  // note → startTick
        var result:  [RawNote]       = []

        for e in events {
            switch e.event {
            case .noteOn(_, let note, let vel) where vel > 0:
                pending[note] = e.absoluteTick

            case .noteOn(_, let note, _), .noteOff(_, let note):
                if let start = pending.removeValue(forKey: note) {
                    // 최소 16분음표(120 ticks)를 보장해 너무 짧은 음표를 안정적으로 스냅
                    let dur = e.absoluteTick > start
                        ? max(e.absoluteTick - start, quantizeGridTicks)
                        : quantizeGridTicks
                    result.append(RawNote(startTick: start, duration: dur, midiNote: note))
                }

            default:
                break
            }
        }

        // 닫히지 않은 noteOn → 4분음표 길이로 마감
        for (note, start) in pending {
            result.append(RawNote(startTick: start, duration: ppqn, midiNote: note))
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
               raw.startTick - last.start <= chordThresholdTicks {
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

    /// remaining 이하에서 가장 큰 Dur 반환 (greedy 쉼표 채우기용)
    private static func largestFitting(_ remaining: UInt32) -> Dur {
        // remaining이 최소 grid(120)보다 작으면 16분음표로 고정 후 호출측에서 guard 처리
        duration(atMost: remaining) ?? table.last!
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
        let lastMeasure = Int(last.start / ticksPerMeasure)
        let firstMeasure = max(limit.map { max(0, lastMeasure + 1 - $0) } ?? 0,
                               min(lastMeasure, (afterEvictedMeasure ?? -1) + 1))
        let visible = Dictionary(grouping: quantized.drop(while: {
            Int($0.start / ticksPerMeasure) < firstMeasure
        }), by: { Int($0.start / ticksPerMeasure) })
        let measures = (firstMeasure...lastMeasure).map { measure in
            let start = UInt32(measure) * ticksPerMeasure
            let end = UInt32(clamping: UInt64(start) + UInt64(ticksPerMeasure))
            return buildLiveMeasure(visible[measure] ?? [], start: start, end: end)
        }
        return encode(ScoreJSON(bpm: bpm, timeSignature: timeSignature, measures: measures))
    }

    private static func buildLiveMeasure(_ groups: [QuantizedGroup], start: UInt32,
                                         end: UInt32) -> ScoreJSON.Measure {
        var voices: [[BeatSlot]] = [[]]
        var cursors = [start]
        for group in groups {
            let voice = cursors.firstIndex { $0 <= group.start } ?? cursors.count
            if voice == cursors.count {
                voices.append([])
                cursors.append(start)
            }
            let remaining = end - group.start
            let proposed = nearestDur(min(group.dur, remaining))
            let duration = proposed.ticks <= remaining ? proposed : largestFitting(remaining)
            voices[voice] += makeRests(from: cursors[voice], to: group.start)
            voices[voice].append(BeatSlot(dur: duration, midiNotes: group.notes, pending: group.pending))
            cursors[voice] = group.start + duration.ticks
        }
        voices[0] += makeRests(from: cursors[0], to: end)
        var measure = encodeMeasure(voices[0])
        if voices.count > 1 {
            // The first voice owns visible rests. Later voices only need padding before notes.
            measure.additionalVoices = voices.dropFirst().map { voice in
                encodeMeasure(voice).notes.map { slot in
                    var slot = slot
                    if slot.isRest { slot.ghost = true }
                    return slot
                }
            }
        }
        return measure
    }

    // MARK: - Step 4: Measure splitting + rest filling

    struct BeatSlot {
        let dur:       Dur
        let midiNotes: [UInt8]  // 비어 있으면 쉼표
        var pending = false
        // Preserve the quantized span for export. The screen still draws dur.
        var quantizedSpan: Range<UInt64>? = nil
    }

    private static func buildMeasures(
        from groups: [QuantizedGroup], ticksPerMeasure: UInt32
    ) -> [[BeatSlot]] {
        guard !groups.isEmpty else { return [] }

        let maxEnd      = groups.map { UInt64($0.start) + UInt64($0.dur) }.max() ?? 0
        let numMeasures = max(1, Int((maxEnd + UInt64(ticksPerMeasure) - 1) / UInt64(ticksPerMeasure)))
        var measures: [[BeatSlot]] = []
        var nextGroup = groups.startIndex

        for m in 0..<numMeasures {
            let mStart = UInt32(clamping: UInt64(m) * UInt64(ticksPerMeasure))
            let mEnd   = UInt32(clamping: UInt64(mStart) + UInt64(ticksPerMeasure))

            var slots:  [BeatSlot] = []
            var cursor: UInt32     = mStart

            while nextGroup < groups.endIndex, groups[nextGroup].start < mEnd {
                let g = groups[nextGroup]
                nextGroup += 1
                // 이미 진행된 cursor 이전 onset이면 건너뜀 (sustained note overlap)
                guard g.start >= cursor else { continue }

                // onset 앞 쉼표
                if g.start > cursor {
                    slots += makeRests(from: cursor, to: g.start)
                    cursor = g.start
                }

                // 소절 경계를 넘지 않는 duration 선택
                let remaining = mEnd - g.start
                let proposed  = nearestDur(min(g.dur, remaining))
                let chosen    = proposed.ticks <= remaining ? proposed : largestFitting(remaining)

                let start = UInt64(g.start)
                slots.append(BeatSlot(dur: chosen, midiNotes: g.notes.sorted(),
                                      quantizedSpan: start..<(start + UInt64(g.dur))))
                cursor = UInt32(clamping: start + UInt64(chosen.ticks))
            }

            // 소절 끝 쉼표
            if cursor < mEnd {
                slots += makeRests(from: cursor, to: mEnd)
            }

            measures.append(slots)
        }

        return measures
    }

    /// `from`부터 `to`까지의 tick 갭을 greedy하게 쉼표 BeatSlot으로 채운다.
    /// from == to이면 빈 배열 반환. from과 to는 모두 quantizeGridTicks의 배수여야 한다.
    private static func makeRests(from start: UInt32, to end: UInt32) -> [BeatSlot] {
        guard end > start else { return [] }
        var remaining = end - start
        var result: [BeatSlot] = []
        while remaining >= quantizeGridTicks {
            let d = largestFitting(remaining)
            // largestFitting이 remaining보다 큰 값을 반환하는 경우 방어
            guard d.ticks <= remaining else { break }
            result.append(BeatSlot(dur: d, midiNotes: []))
            remaining -= d.ticks
        }
        return result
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

    private static func encodeMeasure(_ slots: [BeatSlot]) -> ScoreJSON.Measure {
        let noteSlots: [ScoreJSON.NoteSlot] = slots.map { slot in
            if slot.midiNotes.isEmpty {
                // 쉼표: 트레블 클레프 B4 위치 (VexFlow가 standard rest position으로 이동)
                return ScoreJSON.NoteSlot(
                    keys:        ["b/4"],
                    duration:    slot.dur.base + "r",
                    dots:        slot.dur.dots,
                    isRest:      true,
                    accidentals: [nil]
                )
            } else {
                let pairs = slot.midiNotes.map { vfKey($0) }
                return ScoreJSON.NoteSlot(
                    keys:        pairs.map(\.key),
                    duration:    slot.dur.base,
                    dots:        slot.dur.dots,
                    isRest:      false,
                    accidentals: pairs.map(\.acc),
                    pending: slot.pending ? true : nil
                )
            }
        }
        return ScoreJSON.Measure(notes: noteSlots)
    }
}
