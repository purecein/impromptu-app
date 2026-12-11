import Foundation
import AVFoundation

/// Resolves pitches and lengths in elapsed host time before passing chords to the score renderer.
struct LiveScoreEngine {
    struct Chord: Equatable {
        let start: UInt64
        var end: UInt64?
        var pitches: [UInt8]
    }

    private struct Note {
        let event: LiveScoreFeed.Event
        var end: UInt64?
    }

    private struct Key: Hashable {
        let source: String
        let pitch: UInt8
    }

    private struct LiveChord {
        let start: UInt64
        let eventIndex: Int
        var pitches: Set<UInt8> = []
        var pending = 0
        var latestEnd: UInt64
    }

    private static let chordWindow = AVAudioTime.hostTime(forSeconds: 0.050)
    static let visibleMeasures = 4
    static let fullVisibleMeasures = 16
    private static let historyCapacity = 4_096
    static let maximumHistoryEvents = 8_192
    private let measureLimit: Int
    private var events: [LiveScoreFeed.Event] = []
    private var chords: [LiveChord] = []
    private var pending: [Key: ArraySlice<Int>] = [:]
    private var heldBeforeHistory: [Key: Int] = [:]
    private var remainingEarlier: [Key: Int] = [:]
    private var lastDiscardedTime: UInt64?
    private var protectedOnset: UInt64?
    private var lastEvictedOnset: UInt64?
    private(set) var dropped = 0

    var retainedEventCount: Int { events.count }

    init(measureLimit: Int = Self.visibleMeasures) {
        self.measureLimit = measureLimit
    }

    mutating func ingest(_ batch: [LiveScoreFeed.Event], dropped lost: Int, bpm: Int, meter input: TimeSignature) {
        dropped += lost
        let incoming = batch.filter(accepts).sorted { $0.elapsedHostTime < $1.elapsedHostTime }
        guard let first = incoming.first else { return }
        if let last = events.last, first.elapsedHostTime < last.elapsedHostTime {
            // Replay only when late packets may change the retained sequence.
            let ordered = (events + incoming).sorted { $0.elapsedHostTime < $1.elapsedHostTime }
            rebuild(from: ordered)
        } else {
            for event in incoming { appendOrdered(event) }
        }
        trimHistory(bpm: bpm, meter: input.normalizedForScore)
    }

    private func accepts(_ event: LiveScoreFeed.Event) -> Bool {
        let time = event.elapsedHostTime
        if let lastDiscardedTime, time < lastDiscardedTime { return false }
        guard event.velocity > 0, let protectedOnset, time < protectedOnset else { return true }
        if time == lastDiscardedTime { return false }
        if let lastEvictedOnset, time >= lastEvictedOnset,
           Self.belongsToChord(time, startingAt: lastEvictedOnset) { return false }
        // A late onset just before the kept chord would become its new anchor.
        return protectedOnset - time > Self.chordWindow
    }

    private mutating func appendOrdered(_ event: LiveScoreFeed.Event) {
        let key = Key(source: event.source, pitch: event.note)
        let time = event.elapsedHostTime
        if event.velocity > 0 {
            if chords.last.map({ !Self.belongsToChord(time, startingAt: $0.start) }) ?? true {
                chords.append(LiveChord(start: time, eventIndex: events.count, latestEnd: time))
            }
            let chord = chords.count - 1
            chords[chord].pitches.insert(event.note)
            chords[chord].pending += 1
            pending[key, default: []].append(chord)
        } else if let count = remainingEarlier[key] {
            remainingEarlier[key] = count > 1 ? count - 1 : nil
        } else if let chord = pending[key]?.popFirst() {
            if pending[key]?.isEmpty == true { pending[key] = nil }
            chords[chord].pending -= 1
            chords[chord].latestEnd = time
        } else {
            return // An unmatched Note Off cannot change the live score.
        }
        events.append(event)
    }

    private mutating func rebuild(from ordered: [LiveScoreFeed.Event]) {
        events.removeAll(keepingCapacity: true)
        chords.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        remainingEarlier = heldBeforeHistory
        for event in ordered { appendOrdered(event) }
    }

    private mutating func trimHistory(bpm: Int, meter: TimeSignature) {
        let excess = events.count - Self.maximumHistoryEvents
        let softExcess = events.count - Self.historyCapacity
        let newest = chords.last?.start ?? 0
        let secondsPerBeat = 60 / Double(max(bpm, 1))
        let beatsPerMeasure = Double(meter.numerator) * 4 / Double(meter.denominator)
        // Include a margin for boundary rounding and the renderer's whole-note duration.
        let history = AVAudioTime.hostTime(forSeconds: secondsPerBeat *
            (Double(measureLimit + 1) * beatsPerMeasure + 4) + 0.050)
        let cutoff = newest - min(newest, history)
        let timeTarget = Self.firstIndex(count: events.count) { events[$0].elapsedHostTime >= cutoff }
        let target = max(timeTarget, softExcess)
        guard target > 0 else { return }

        let measureTicks = ScoreRenderer.measureTicks(meter)
        func measure(at index: Int) -> Int {
            ScoreRenderer.measureIndex(at: Self.ticks(chords[index].start, bpm: bpm), measureTicks: measureTicks)
        }
        var removeCount = 0
        if !chords.isEmpty {
            let latestMeasure = measure(at: chords.count - 1)
            let nextChord = Self.firstIndex(count: chords.count) { chords[$0].eventIndex >= target }
            var firstKept = Self.firstIndex(count: chords.count) { measure(at: $0) >= latestMeasure }
            if nextChord < firstKept {
                let nextMeasure = measure(at: nextChord)
                if nextChord > 0, measure(at: nextChord - 1) == nextMeasure {
                    firstKept = Self.firstIndex(count: chords.count) { measure(at: $0) > nextMeasure }
                } else {
                    firstKept = nextChord
                }
            }
            removeCount = chords[firstKept].eventIndex
            if firstKept > 0 { lastEvictedOnset = chords[firstKept - 1].start }
        }
        if removeCount < excess {
            // Even a single dense measure must fit. Make room for subsequent drains.
            let fallback = Self.firstIndex(count: chords.count) { chords[$0].eventIndex >= softExcess }
            removeCount = fallback < chords.count ? chords[fallback].eventIndex : softExcess
        }
        guard removeCount > 0 else { return }
        lastDiscardedTime = events[removeCount - 1].elapsedHostTime
        // Preserve FIFO pairing when the oldest occurrence of a repeated pitch is evicted.
        for event in events.prefix(removeCount) {
            let key = Key(source: event.source, pitch: event.note)
            let count = heldBeforeHistory[key, default: 0]
            if event.velocity == 0 {
                heldBeforeHistory[key] = count > 1 ? count - 1 : nil
            } else if count > 0 || heldBeforeHistory.count < Self.historyCapacity {
                heldBeforeHistory[key] = count + 1
            }
        }
        rebuild(from: Array(events.dropFirst(removeCount)))
        protectedOnset = chords.first?.start
    }

    private static func firstIndex(count: Int, where matches: (Int) -> Bool) -> Int {
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if matches(middle) { upper = middle } else { lower = middle + 1 }
        }
        return lower
    }

    func liveJSON(bpm: Int, meter input: TimeSignature) -> String {
        let meter = input.normalizedForScore
        let measureTicks = ScoreRenderer.measureTicks(meter)
        let lastMeasure = chords.last.map {
            ScoreRenderer.measureIndex(at: Self.ticks($0.start, bpm: bpm), measureTicks: measureTicks)
        } ?? 0
        let firstMeasure = max(0, lastMeasure + 1 - measureLimit)
        let first = Self.firstIndex(count: chords.count) {
            ScoreRenderer.measureIndex(at: Self.ticks(chords[$0].start, bpm: bpm),
                                       measureTicks: measureTicks) >= firstMeasure
        }
        let visible = chords.indices.dropFirst(first).map { index in
            let chord = chords[index]
            let end: UInt64?
            if index + 1 < chords.count {
                let next = chords[index + 1].start
                end = chord.pending > 0 ? next : min(chord.latestEnd, next)
            } else {
                end = chord.pending > 0 ? nil : chord.latestEnd
            }
            return Chord(start: chord.start, end: end, pitches: chord.pitches.sorted())
        }
        return Self.render(visible, bpm: bpm, meter: meter, limit: measureLimit, lastEvictedOnset: lastEvictedOnset)
    }

    /// Each track is one source, in file order and at 480 PPQN.
    static func finalJSON(tracks: [[TickedMIDIEvent]], savedBPM: Int, meter: TimeSignature) -> String {
        if tracks.count == 1, let track = tracks.first {
            return ScoreRenderer.buildJSON(events: track, bpm: savedBPM, timeSignature: meter)
        }

        // Pair Note On/Off per source using the file renderer's channel-aware FIFO.
        let notes = tracks.flatMap { ScoreRenderer.extractNotes(from: $0) }
            .sorted { $0.startTick < $1.startTick }
        let threshold = ticks(chordWindow, bpm: savedBPM)
        var groups: [ScoreRenderer.RawChordGroup] = []
        for note in notes {
            if let last = groups.last, note.startTick - last.start <= threshold,
               !last.notes.contains(note.midiNote) {
                groups[groups.count - 1] = .init(start: last.start, maxDur: max(last.maxDur, note.duration),
                                                  notes: last.notes + [note.midiNote])
            } else {
                groups.append(.init(start: note.startTick, maxDur: note.duration, notes: [note.midiNote]))
            }
        }

        // Clip repeated pitches on the displayed grid and keep one step for coincident attacks.
        let step = ScoreRenderer.ppqn / 4
        var nextStart: [UInt8: UInt32] = [:]
        let clipped = groups.reversed().map { group in
            let start = ((group.start + step / 2) / step) * step
            let pitchesByDuration = Dictionary(grouping: group.notes) { pitch in
                let gap = nextStart[pitch].map { $0 - start }
                nextStart[pitch] = start
                guard let gap, gap <= group.maxDur else { return max(step, group.maxDur) }
                return ScoreRenderer.duration(atMost: gap)?.ticks ?? step
            }
            return pitchesByDuration.sorted { $0.key < $1.key }.map { entry in
                ScoreRenderer.RawChordGroup(start: start, maxDur: entry.key, notes: entry.value.sorted())
            }
        }
        return ScoreRenderer.buildLiveJSON(groups: clipped.reversed().flatMap { $0 },
                                           bpm: savedBPM, timeSignature: meter, limit: nil)
    }

    static func resolve(_ events: [LiveScoreFeed.Event], forceOnNext: Bool = true) -> [Chord] {
        resolveOrdered(events.sorted(by: { $0.elapsedHostTime < $1.elapsedHostTime }),
                       forceOnNext: forceOnNext)
    }

    private static func resolveOrdered(_ events: [LiveScoreFeed.Event], forceOnNext: Bool) -> [Chord] {
        var notes: [Note] = []
        var pending: [Key: [Int]] = [:]
        var paired: [Key: Int] = [:]
        for event in events {
            let key = Key(source: event.source, pitch: event.note)
            if event.velocity > 0 {
                pending[key, default: []].append(notes.count)
                notes.append(Note(event: event))
            } else {
                let next = paired[key, default: 0]
                if let starts = pending[key], next < starts.count {
                    notes[starts[next]].end = event.elapsedHostTime
                    paired[key] = next + 1
                }
            }
        }

        var chords: [Chord] = []
        var start = 0
        while start < notes.count {
            let onset = notes[start].event.elapsedHostTime
            var next = start + 1
            while next < notes.count, belongsToChord(notes[next].event.elapsedHostTime, startingAt: onset) {
                next += 1
            }
            let successor = forceOnNext && next < notes.count ? notes[next].event.elapsedHostTime : nil
            var pitches: Set<UInt8> = []
            var latestEnd = onset
            var hasPending = false
            for note in notes[start..<next] {
                pitches.insert(note.event.note)
                if let successor {
                    latestEnd = max(latestEnd, min(note.end ?? successor, successor))
                } else if let end = note.end {
                    latestEnd = max(latestEnd, end)
                } else {
                    hasPending = true
                }
            }
            chords.append(Chord(start: onset, end: hasPending ? nil : latestEnd, pitches: pitches.sorted()))
            start = next
        }
        return chords
    }

    private static func belongsToChord(_ time: UInt64, startingAt onset: UInt64) -> Bool {
        time - onset <= chordWindow
    }

    static func ticks(_ hostTime: UInt64, bpm: Int) -> UInt32 {
        let ticksPerSecond = Double(max(bpm, 1)) * Double(ScoreRenderer.ppqn) / 60
        return scaleToScoreTicks(AVAudioTime.seconds(forHostTime: hostTime) * ticksPerSecond)
    }

    static func finalTick(_ tick: UInt32, ppqn: UInt16) -> UInt32 {
        scaleToScoreTicks(Double(tick) * Double(ScoreRenderer.ppqn) / Double(ppqn))
    }

    private static func scaleToScoreTicks(_ tick: Double) -> UInt32 {
        UInt32(min(tick.rounded(), Double(UInt32.max - 65_536)))
    }

    private static func render(_ chords: [Chord], bpm: Int, meter input: TimeSignature, limit: Int?,
                               lastEvictedOnset: UInt64? = nil) -> String {
        let meter = input.normalizedForScore
        let groups = chords.map { chord in
            let start = ticks(chord.start, bpm: bpm)
            return ScoreRenderer.RawChordGroup(
                start: start,
                maxDur: chord.end.map { ticks($0, bpm: bpm) - start } ?? 0,
                notes: chord.pitches,
                pending: chord.end == nil
            )
        }
        let evictedMeasure = lastEvictedOnset.map {
            ScoreRenderer.measureIndex(at: ticks($0, bpm: bpm), measureTicks: ScoreRenderer.measureTicks(meter))
        }
        return ScoreRenderer.buildLiveJSON(groups: groups, bpm: bpm, timeSignature: meter, limit: limit,
                                           afterEvictedMeasure: evictedMeasure)
    }
}
