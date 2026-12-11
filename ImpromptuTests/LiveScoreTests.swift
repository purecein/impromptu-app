import AVFoundation
import Foundation
import Testing
@testable import Impromptu

private func finalJSON(events: [LiveScoreFeed.Event], savedBPM: Int, meter: TimeSignature) -> String {
    let tracks = Dictionary(grouping: events, by: \.source).values.map { events in
        events.sorted { $0.elapsedHostTime < $1.elapsedHostTime }.map { event in
            TickedMIDIEvent(
                event: event.velocity == 0 ? .noteOff(channel: 0, note: event.note)
                    : .noteOn(channel: 0, note: event.note, velocity: event.velocity),
                absoluteTick: LiveScoreEngine.ticks(event.elapsedHostTime, bpm: savedBPM)
            )
        }
    }
    return LiveScoreEngine.finalJSON(tracks: tracks, savedBPM: savedBPM, meter: meter)
}

struct LiveScoreTests {
    private static let common = TimeSignature(numerator: 4, denominator: 4)
    private static let waltz = TimeSignature(numerator: 3, denominator: 4)

    private func host(_ ms: Int) -> UInt64 {
        AVAudioTime.hostTime(forSeconds: Double(ms) / 1_000)
    }

    private func note(_ pitch: UInt8, _ ms: Int, velocity: UInt8 = 90,
                      source: String = "Keyboard") -> LiveScoreFeed.Event {
        .init(note: pitch, velocity: velocity, elapsedHostTime: host(ms), source: source)
    }

    @Test func noteOnIsVisibleBeforeNoteOffAndUsesMinimumDuration() throws {
        var engine = LiveScoreEngine()
        engine.ingest([note(60, 0)], dropped: 0, bpm: 120, meter: Self.common)
        let pending = try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common))
        #expect(pending.map(\.keys) == [["c/4"]])
        #expect(pending.first?.duration == "16")
        #expect(pending.first?.pending == true)

        engine.ingest([note(60, 500, velocity: 0)], dropped: 0, bpm: 120, meter: Self.common)
        let confirmed = try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common))
        #expect(confirmed.first?.duration == "q")
        #expect(confirmed.first?.pending == nil)
    }

    @Test func nextNonChordOnsetForcesOpenNoteAtItsTimestamp() {
        let events = [note(60, 0), note(64, 250), note(60, 900, velocity: 0)]
        #expect(LiveScoreEngine.resolve(events) == [
            .init(start: 0, end: host(250), pitches: [60]),
            .init(start: host(250), end: nil, pitches: [64])
        ])
    }

    @Test(arguments: [49, 50, 51])
    func groupsAcrossSourcesBeforeQuantizingAtFiftyMilliseconds(gap: Int) throws {
        let batch = [note(64, gap, source: "Second"), note(60, 0)]
        let chords = LiveScoreEngine.resolve(batch)
        #expect(chords.map(\.pitches) == (gap <= 50 ? [[60, 64]] : [[60], [64]]))
        // At 120 BPM both onsets round to tick zero. Keep the independent groups in the display.
        var engine = LiveScoreEngine()
        engine.ingest(batch, dropped: 0, bpm: 120, meter: Self.common)
        let pitches = try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common)).map(\.keys)
        #expect(pitches == (gap <= 50 ? [["c/4", "e/4"]] : [["c/4"], ["e/4"]]))
    }

    @Test func chordEndsAtTheLastNoteOffAcrossSources() {
        let partial = [note(60, 0), note(64, 49, source: "Second"), note(60, 300, velocity: 0)]
        #expect(LiveScoreEngine.resolve(partial).first?.end == nil)
        let complete = partial + [note(64, 400, velocity: 0, source: "Second"), note(67, 500)]
        #expect(LiveScoreEngine.resolve(complete).first?.end == host(400))
    }

    @Test func samePitchAcrossSourcesPairsIndependently() {
        let events = [note(60, 0), note(60, 30, source: "Second"), note(60, 200, velocity: 0),
                      note(60, 600, velocity: 0, source: "Second")]
        #expect(LiveScoreEngine.resolve(events) == [.init(start: 0, end: host(600), pitches: [60])])
    }

    @Test func liveAndFinalUseTheirOwnTempoAndHonorMeter() throws {
        let events = [note(60, 0), note(60, 500, velocity: 0), note(62, 1_500), note(62, 1_750, velocity: 0)]
        var engine = LiveScoreEngine()
        engine.ingest(events, dropped: 0, bpm: 120, meter: Self.waltz)
        let live = try score(engine.liveJSON(bpm: 120, meter: Self.waltz))
        #expect(live.bpm == 120)
        #expect(live.timeSignature == Self.waltz)
        #expect(live.measures.count == 2)
        #expect(live.measures.first?.notes.first?.duration == "q")
        #expect(live.measures.last?.notes.first?.keys == ["d/4"])
        let saved = try score(finalJSON(events: events, savedBPM: 60, meter: Self.waltz))
        #expect(saved.bpm == 60)
        #expect(saved.timeSignature == Self.waltz)
        #expect(saved.measures.count == 1)
        #expect(saved.measures.first?.notes.first?.duration == "8")
    }

    @Test func waitingIsEmptyAndLiveWindowKeepsLatestFourMeasures() throws {
        var engine = LiveScoreEngine()
        let blank = try score(engine.liveJSON(bpm: 120, meter: Self.waltz))
        #expect(blank.timeSignature == Self.waltz)
        #expect(blank.measures.count == 1)
        #expect(blank.measures.first?.notes.isEmpty == true)
        let events = (0..<8).flatMap { bar in
            [note(UInt8(60 + bar), bar * 1_500), note(UInt8(60 + bar), bar * 1_500 + 500, velocity: 0)]
        }
        engine.ingest(events, dropped: 0, bpm: 120, meter: Self.waltz)
        let live = try score(engine.liveJSON(bpm: 120, meter: Self.waltz))
        #expect(live.measures.count == 4)
        #expect(live.measures.last?.notes.first?.keys == ["g/4"])
        let saved = try score(finalJSON(events: events, savedBPM: 120, meter: Self.waltz))
        #expect(saved.measures.count == 8)
    }

    @Test func preservesOffOrderingForRepeatedPitchAfterEarlierOnLeavesWindow() throws {
        var engine = LiveScoreEngine()
        engine.ingest([note(60, 0)], dropped: 0, bpm: 120, meter: Self.common)
        engine.ingest([note(60, 15_000), note(60, 15_300, velocity: 0)],
                      dropped: 0, bpm: 120, meter: Self.common)
        let pending = try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common))
        #expect(pending.map(\.pending) == [true])
        engine.ingest([note(60, 15_500, velocity: 0)], dropped: 0, bpm: 120, meter: Self.common)
        let confirmed = try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common))
        #expect(confirmed.map(\.duration) == ["q"])
    }

    @Test(arguments: [TimeSignature(numerator: 4, denominator: 0),
                      TimeSignature(numerator: 0, denominator: 4),
                      TimeSignature(numerator: 4, denominator: 3)])
    func malformedMeterUsesCommonTimeInLiveAndFileRenderers(meter: TimeSignature) throws {
        let batch = [note(60, 0), note(60, 500, velocity: 0)]
        var engine = LiveScoreEngine()
        engine.ingest(batch, dropped: 0, bpm: 120, meter: meter)
        let live = engine.liveJSON(bpm: 120, meter: meter)
        #expect(try score(live) == score(engine.liveJSON(bpm: 120, meter: Self.common)))
        #expect(try spelledNotes(live).map(\.keys) == [["c/4"]])
        let final = finalJSON(events: batch, savedBPM: 120, meter: meter)
        #expect(try score(final).timeSignature == Self.common)

        let events = [
            TickedMIDIEvent(event: .noteOn(channel: 0, note: 60, velocity: 90), absoluteTick: 0),
            TickedMIDIEvent(event: .noteOff(channel: 0, note: 60), absoluteTick: 480)
        ]
        let file = ScoreRenderer.buildJSON(events: events, bpm: 120, timeSignature: meter)
        #expect(try score(file) == score(ScoreRenderer.buildJSON(events: events, bpm: 120)))
        #expect(try spelledNotes(file).map(\.keys) == [["c/4"]])
    }

    @Test(arguments: [TimeSignature(numerator: 1, denominator: 1),
                      TimeSignature(numerator: 33, denominator: 4)])
    func preservesLegacySMFMeterInFileAndLiveRenderers(meter: TimeSignature) throws {
        let tickEvents = [
            TickedMIDIEvent(event: .noteOn(channel: 0, note: 60, velocity: 90), absoluteTick: 1_920),
            TickedMIDIEvent(event: .noteOff(channel: 0, note: 60), absoluteTick: 2_400)
        ]
        var data = MIDIFileWriter.buildSMFFromTicks(tickEvents: tickEvents, ppqn: 480, bpm: 120)
        let signature = try #require(data.range(of: Data([0xFF, 0x58, 0x04])))
        data[signature.upperBound] = UInt8(meter.numerator)
        data[signature.upperBound + 1] = UInt8(meter.denominator.trailingZeroBitCount)
        let parsed = try MIDIFileReader.parse(data: data)
        #expect(parsed.timeSignature == meter)
        let json = ScoreRenderer.buildJSON(events: parsed.tickEvents, bpm: parsed.bpm, timeSignature: parsed.timeSignature)
        #expect(try score(json).timeSignature == meter)
        #expect(try score(json).measures.count == (meter.denominator == 1 ? 2 : 1))
        #expect(try spelledNotes(json).map(\.keys) == [["c/4"]])

        let batch = [note(60, 2_000), note(60, 2_500, velocity: 0)]
        var engine = LiveScoreEngine()
        engine.ingest(batch, dropped: 0, bpm: 120, meter: meter)
        #expect(try score(engine.liveJSON(bpm: 120, meter: meter)).timeSignature == meter)
        #expect(try score(finalJSON(events: batch, savedBPM: 120, meter: meter)).timeSignature == meter)
    }

    @Test func unmatchedNoteOffFloodDoesNotGrowHistoryOrChangeScore() throws {
        var engine = LiveScoreEngine()
        engine.ingest([note(60, 0), note(60, 500, velocity: 0)], dropped: 0, bpm: 120, meter: Self.common)
        let before = try score(engine.liveJSON(bpm: 120, meter: Self.common))
        for drain in 0..<100 {
            let offs = (0..<256).map { note(60, 501 + drain * 256 + $0, velocity: 0) }
            engine.ingest(offs, dropped: 0, bpm: 120, meter: Self.common)
            #expect(engine.retainedEventCount == 2)
        }
        #expect(try score(engine.liveJSON(bpm: 120, meter: Self.common)) == before)
    }

    @Test func hardLimitAppliesEvenWithoutAnotherChordOrMeasure() throws {
        var engine = LiveScoreEngine()
        let chord = Array(repeating: note(60, 0), count: 256)
        for _ in 0..<36 {
            engine.ingest(chord, dropped: 0, bpm: 120, meter: Self.common)
            #expect(engine.retainedEventCount <= LiveScoreEngine.maximumHistoryEvents)
        }
        let visible = try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common))
        #expect(visible.map(\.keys) == [["c/4"]])
        #expect(visible.first?.pending == true)
    }

    @Test func lateOnsetCannotReanchorFirstRetainedChord() throws {
        var engine = LiveScoreEngine()
        let retained = Array(repeating: note(64, 2_010), count: 4_096)
        engine.ingest([note(60, 1_930)] + retained, dropped: 0, bpm: 120, meter: Self.common)
        let before = try score(engine.liveJSON(bpm: 120, meter: Self.common))
        #expect(try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common)).map(\.keys) == [["e/4"]])
        engine.ingest([note(67, 1_920), note(69, 1_975)], dropped: 0, bpm: 120, meter: Self.common)
        #expect(try score(engine.liveJSON(bpm: 120, meter: Self.common)) == before)

        engine.ingest([note(67, 2_035)], dropped: 0, bpm: 120, meter: Self.common)
        #expect(try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common)).map(\.keys) == [["e/4", "g/4"]])
    }

    @Test func retainedLateNoteOffStillPairsWithEarlierOnset() throws {
        var engine = LiveScoreEngine()
        engine.ingest([note(60, 0), note(64, 500)], dropped: 0, bpm: 120, meter: Self.common)
        engine.ingest([note(60, 125, velocity: 0)], dropped: 0, bpm: 120, meter: Self.common)
        let visible = try spelledNotes(engine.liveJSON(bpm: 120, meter: Self.common))
        #expect(visible.map(\.duration) == ["16", "16"])
        #expect(visible.map(\.pending) == [nil, true])
    }

    @Test func capacityEvictionKeepsRetainedMeasuresAndChordMembership() throws {
        let meter = TimeSignature(numerator: 32, denominator: 4)
        let bpm = 40
        var engine = LiveScoreEngine()
        let onsets = (0...4_096).map { index in note(UInt8(60 + index % 12), index * 40) }
        engine.ingest(Array(onsets.dropLast()), dropped: 0, bpm: bpm, meter: meter)
        let before = try score(engine.liveJSON(bpm: bpm, meter: meter))
        engine.ingest(Array(onsets.suffix(1)), dropped: 0, bpm: bpm, meter: meter)
        let after = try score(engine.liveJSON(bpm: bpm, meter: meter))

        // Capacity is crossed mid-chord. The oldest whole measure disappears, and
        // the two overlapping completed measures retain their keys, voices and durations.
        #expect(before.measures.count == 4)
        #expect(after.measures.count == 3)
        #expect(Array(before.measures.dropFirst().dropLast()) == Array(after.measures.dropLast()))
    }

    @Test func finalUsesActualOffInsteadOfLiveForcedOff() {
        let events = [note(60, 0), note(64, 200), note(64, 300, velocity: 0), note(60, 760, velocity: 0)]
        #expect(LiveScoreEngine.resolve(events).first?.end == host(200))
        #expect(LiveScoreEngine.resolve(events, forceOnNext: false).first?.end == host(760))
    }

    @Test func feedDropsOldestAndCountsLossPerDrain() {
        var feed = LiveScoreFeed(capacity: 3)
        for pitch in UInt8(60)...65 { feed.append(note(pitch, 0)) }
        #expect(feed.count == 3)
        #expect(feed.dropped == 3)

        var spare = LiveScoreFeed(capacity: 3)
        swap(&feed, &spare)
        #expect(feed.count == 0)
        #expect(spare.consume().map(\.note) == [63, 64, 65])
        #expect(spare.dropped == 0)
        feed.append(note(66, 1))
        #expect(feed.consume().map(\.note) == [66])
        #expect(feed.dropped == 0)
    }

    @Test @MainActor func recordingFeedMatchesRoutingAndSharedFileOrigin() throws {
        var template = Template.makeDefault()
        template.recordingStartMode = .firstNote
        template.liveScoreMode = .mini
        template.metronomeEnabled = true
        let input = RecordingMIDIInput(template: template, resolvedPreset: nil, now: { Date() })
        let keyboard = "Keyboard"
        let second = "Second"
        input.updateRouting(.init(disabledSources: ["Disabled"], triggers: [
            keyboard: .init(start: .init(kind: .note, number: 50), bpmKnobCC: 10)
        ]))
        let origin = host(1_000)
        var id: UUID?
        input.control(.start(Date()), hostTime: origin) { result in
            if case .waiting(let waitingID, _, _, _) = result { id = waitingID }
        }
        let sessionID = try #require(id)
        var batch = LiveScoreFeed()
        input.drainLiveScore(id: sessionID, into: &batch)
        #expect(batch.count == 0)
        func receive(_ event: MIDIEvent, ms: Int, source: String) {
            input.receive(event, hostTime: host(ms), source: source, play: { _ in }, publish: { _ in })
        }
        receive(.noteOn(channel: 0, note: 50, velocity: 90), ms: 1_100, source: keyboard)
        // Remove the live mapping after arming. The capture's frozen note exclusion still applies.
        input.updateRouting(.init(disabledSources: ["Disabled"], triggers: [keyboard: .init(bpmKnobCC: 10)]))
        receive(.noteOn(channel: 0, note: 60, velocity: 90), ms: 1_250, source: keyboard)
        receive(.noteOn(channel: 0, note: 50, velocity: 90), ms: 1_255, source: keyboard)
        receive(.noteOff(channel: 0, note: 50), ms: 1_256, source: keyboard)
        receive(.noteOn(channel: 0, note: 62, velocity: 90), ms: 1_200, source: keyboard)
        receive(.noteOn(channel: 0, note: 61, velocity: 90), ms: 1_260, source: "Disabled")
        receive(.controlChange(channel: 0, controller: 10, value: 2), ms: 1_261, source: keyboard)
        receive(.aftertouch(channel: 0, pressure: 30), ms: 1_270, source: keyboard)
        receive(.noteOn(channel: 1, note: 64, velocity: 95), ms: 1_280, source: second)
        receive(.noteOn(channel: 1, note: 64, velocity: 0), ms: 1_350, source: second)
        receive(.noteOff(channel: 0, note: 60), ms: 1_400, source: keyboard)

        input.drainLiveScore(id: UUID(), into: &batch)
        #expect(batch.count == 0)
        input.drainLiveScore(id: sessionID, into: &batch)
        let recorded = batch.consume()
        #expect(recorded.map(\.note) == [60, 64, 64, 60])
        #expect(recorded.map(\.source) == [keyboard, second, second, keyboard])
        #expect(recorded.map(\.velocity) == [90, 95, 0, 0])
        #expect(recorded.map(\.elapsedHostTime) == [1_250, 1_280, 1_350, 1_400].map { host($0) - origin })

        let stopTime = host(3_000)
        input.control(.stop(sessionID: sessionID), hostTime: stopTime) { _ in }
        let stop = try #require(input.takeStoppedRecording(id: sessionID))
        let captured = stop.capture.finishedTracks(stopHostTime: stopTime).flatMap { source, track in
            track.compactMap { LiveScoreFeed.Event($0.event, elapsedHostTime: $0.hostTime - origin, source: source) }
        }.sorted { $0.elapsedHostTime < $1.elapsedHostTime }
        #expect(captured.map(\.note) == recorded.map(\.note))
        #expect(captured.map(\.source) == recorded.map(\.source))
        #expect(captured.map(\.velocity) == recorded.map(\.velocity))
        #expect(captured.map(\.elapsedHostTime) == recorded.map(\.elapsedHostTime))
    }

    @Test func throttleAllowsAtMostTenSubmissionsPerSecond() {
        var throttle = LiveScoreRenderThrottle()
        let start = ContinuousClock.now
        let submissions = (0..<1_000).filter { ms in
            throttle.shouldRender(at: start + .milliseconds(ms))
        }
        #expect(submissions == Array(stride(from: 0, to: 1_000, by: 100)))
        #expect(throttle.remaining(at: start + .milliseconds(999)) == .milliseconds(1))
        let nextSecond = throttle.shouldRender(at: start + .seconds(1))
        #expect(nextSecond)
    }

    @Test func renderQueueSkipsIdenticalScoreIncludingReorderedJSONKeys() {
        var queue = ScoreView.RenderQueue()
        let score = #"{"bpm":120,"measures":[{"notes":[]}]}"#
        queue.request(score)
        #expect(queue.take() == score)

        queue.request(score)
        #expect(queue.take() == nil)

        queue.request(#"{"measures":[{"notes":[]}],"bpm":120}"#)
        #expect(queue.take() == nil)
    }

    @Test func renderQueueKeepsOnlyLatestChangeAndSkipsReturnToSubmittedScore() {
        var queue = ScoreView.RenderQueue()
        let first = #"{"measures":[{"notes":[{"keys":["c/4"]}]}]}"#
        let second = #"{"measures":[{"notes":[{"keys":["d/4"]}]}]}"#
        let third = #"{"measures":[{"notes":[{"keys":["e/4"]}]}]}"#
        queue.request(first)
        #expect(queue.take() == first)

        queue.request(second)
        queue.request(first)
        #expect(queue.take() == nil)

        queue.request(second)
        queue.request(third)
        #expect(queue.take() == third)
        #expect(queue.take() == nil)
    }

    @Test @MainActor func renderBridgeUsesFixedScriptWithNamedArguments() {
        #expect(ScoreView.renderScript == "window.renderScore(json, live);")
    }

    @Test @MainActor func miniVisibilityAcrossTransportStates() {
        for mode in [LiveScoreMode.off, .mini, .full] {
            var template = Template.makeDefault()
            template.liveScoreMode = mode
            let session = RecordingSession(template: template)
            func visible() -> Bool {
                LiveScoreMiniView.isVisible(mode: session.template.liveScoreMode, state: session.state)
            }
            #expect(!visible())
            session.waitForFirstNote(template: template, effectiveTempo: 120)
            #expect(visible() == (mode == .mini))
            session.start(template: template, effectiveTempo: 120, resolvedPreset: nil, at: Date())
            #expect(visible() == (mode == .mini))
            session.reset(to: template)
            #expect(!visible())
        }
    }

    private struct Score: Decodable, Equatable {
        let bpm: Int
        let timeSignature: TimeSignature
        let measures: [Measure]
        struct Measure: Decodable, Equatable {
            let notes: [Note]
            let additionalVoices: [[Note]]?
        }
        struct Note: Decodable, Equatable {
            let keys: [String]
            let duration: String
            let dots: Int
            let isRest: Bool
            let accidentals: [String?]
            let pending: Bool?
            let ghost: Bool?
        }
    }

    private func score(_ json: String) throws -> Score {
        try JSONDecoder().decode(Score.self, from: Data(json.utf8))
    }

    private func spelledNotes(_ json: String) throws -> [Score.Note] {
        try score(json).measures.flatMap { $0.notes + ($0.additionalVoices ?? []).flatMap { $0 } }
            .filter { !$0.isRest }
    }
}

#if DEBUG
import AppKit
import SwiftUI
import WebKit

struct LiveScoreMemoryDiagnostic {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["IMPROMPTU_LIVE_SCORE_MEMORY"] == "1"))
    @MainActor func measuresMiniActivationAndOneMinuteOfRendering() async throws {
        let result = try await Self.measure()
        print(String(format: "Live score app phys_footprint (MiB): before %.2f, active %.2f (%+.2f), after 60 s %.2f (%+.2f)",
                     result.before, result.active, result.active - result.before,
                     result.after, result.after - result.before))
    }

    @MainActor
    static func measure() async throws -> (before: Double, active: Double, after: Double) {
        let meter = TimeSignature(numerator: 4, denominator: 4)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Color.clear)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let before = try footprintMiB()

        var input = LiveScoreFeed()
        weak var webView: WKWebView?
        let view = LiveScoreMiniView(bpm: 120, meter: meter, drain: { output in
            guard input.count > 0 else { return }
            swap(&input, &output)
        }, onWebViewCreated: { webView = $0 })
        window.contentView = NSHostingView(rootView: view)
        for _ in 0..<50 {
            if let webView, await hasScore(in: webView) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let webView, await hasScore(in: webView) else { throw DiagnosticError.renderUnavailable }
        let active = try footprintMiB()

        let start = ContinuousClock.now
        for beat in 0..<240 {
            let offset = Duration.milliseconds(250 * beat)
            try await Task.sleep(until: start + offset, clock: .continuous)
            let pitch = UInt8(60 + beat % 12)
            let on = AVAudioTime.hostTime(forSeconds: Double(beat) / 4)
            input.append(.init(note: pitch, velocity: 95, elapsedHostTime: on, source: "Diagnostic"))
            try await Task.sleep(until: start + offset + .milliseconds(200), clock: .continuous)
            let off = AVAudioTime.hostTime(forSeconds: Double(beat) / 4 + 0.2)
            input.append(.init(note: pitch, velocity: 0, elapsedHostTime: off, source: "Diagnostic"))
        }
        try await Task.sleep(until: start + .seconds(60), clock: .continuous)
        guard await hasScore(in: webView, withNotes: true) else { throw DiagnosticError.renderUnavailable }
        return (before, active, try footprintMiB())
    }

    private enum DiagnosticError: Error { case footprintUnavailable, renderUnavailable }

    @MainActor
    private static func hasScore(in webView: WKWebView, withNotes: Bool = false) async -> Bool {
        let selector = withNotes ? "#score svg .vf-stavenote" : "#score svg"
        let script = "Boolean(document.querySelector('\(selector)')) && !document.querySelector('#err')?.textContent"
        return (try? await webView.evaluateJavaScript(script)) as? Bool == true
    }

    private static func footprintMiB() throws -> Double {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw DiagnosticError.footprintUnavailable }
        return Double(info.phys_footprint) / 1_048_576
    }
}
#endif

@MainActor
struct LiveScoreWindowTests {
    private final class ScoreWindowDouble: ScoreWindowControlling {
        var content: ScoreWindowContent.Source
        var activations = 0
        let onClose: () -> Void

        init(content: ScoreWindowContent.Source, onClose: @escaping () -> Void) {
            self.content = content
            self.onClose = onClose
        }

        func display(_ content: ScoreWindowContent.Source) { self.content = content }
        func bringForward() { activations += 1 }
        func close() { onClose() }
    }

    private final class WindowDouble: LiveScoreWindowPresenting {
        var isLiveScoreOpen = false
        var openings: [LiveScoreWindowFrame] = []
        var updates: [LiveScoreWindowFrame] = []

        func showLiveScore(_ frame: LiveScoreWindowFrame) {
            isLiveScoreOpen = true
            openings.append(frame)
        }

        func updateLiveScore(_ frame: LiveScoreWindowFrame) { updates.append(frame) }
        func hideLiveScore() { isLiveScoreOpen = false }
    }

    @Test func fileRequestUsesSeparateWindowWhileSameTakeIsStillShownLive() throws {
        var windows: [ScoreWindowDouble] = []
        let manager = ScoreWindowManager { source, _, onClose in
            let window = ScoreWindowDouble(content: source, onClose: onClose)
            windows.append(window)
            return window
        }
        let url = URL(fileURLWithPath: "/tmp/score-window-test.mid")
        let item = RecordingItem(date: Date(), state: .saved(urls: [url], bpm: 120, duration: 1))
        manager.showLiveScore(.playing(json: "playing", bpm: 120))
        manager.updateLiveScore(.finished(json: "merged", bpm: 120, item: item))
        manager.open(item: item)
        manager.open(item: item)

        #expect(manager.isLiveScoreOpen)
        #expect(windows.count == 2)
        let live = try #require(windows.first)
        let file = try #require(windows.dropFirst().first)
        guard case .live(.finished(let json, _, _)) = live.content,
              case .file(let displayed) = file.content else {
            Issue.record("Expected the live frame and recording file in separate windows")
            return
        }
        #expect(json == "merged")
        #expect(displayed.id == item.id)
        #expect(displayed.savedURLs == [url])
        #expect(live.activations == 1)
        #expect(file.activations == 2)
    }

    @Test(arguments: [LiveScoreMode.off, .mini, .full],
          [RecordingSession.State.idle, .waitingForFirstNote, .recording])
    func visibility(mode: LiveScoreMode, state: RecordingSession.State) {
        let active = state != .idle
        #expect(LiveScoreWindowController.isVisible(mode: mode, state: state) == (mode == .full && active))
        #expect(LiveScoreMiniView.isVisible(mode: mode, state: state) == (mode == .mini && active))
    }

    @Test(arguments: [RecordingStartMode.firstNote, .immediate])
    func requestsWindowOncePerSessionAndResetsOnNextTake(startMode: RecordingStartMode) async throws {
        try await withStore(mode: .dialog, startMode: startMode) { store, window in
            let origin = AVAudioTime.hostTime(forSeconds: 1)
            store.startRecording(hostTime: origin)
            await drainMainQueue()
            #expect(window.openings.count == 1)

            recordNotes(store, origin: origin)
            await drainMainQueue()
            #expect(window.openings.count == 1)

            store.stopRecording(hostTime: origin + AVAudioTime.hostTime(forSeconds: 2))
            await drainMainQueue()
            #expect(window.isLiveScoreOpen)
            let (_, _, finished) = try finalFrame(window)
            #expect(finished.measures.flatMap(\.notes).contains { $0.keys == ["c/4"] })

            store.startRecording(hostTime: origin + AVAudioTime.hostTime(forSeconds: 3))
            await drainMainQueue()
            #expect(window.openings.count == 2)
            let frame = try #require(window.openings.last)
            guard case .playing(let json, _) = frame else {
                Issue.record("The new take must start with a live frame.")
                return
            }
            let fresh = try decode(json)
            #expect(fresh.measures.count == 1)
            #expect(fresh.measures.first?.notes.isEmpty == true)
            let updatesBeforeSave = window.updates.count
            store.savePending(bpm: 60)
            #expect(window.updates.count == updatesBeforeSave)
        }
    }

    @Test func closingWhileWaitingDoesNotReopenOnFirstNote() async throws {
        try await withStore(mode: .dialog, startMode: .firstNote) { store, window in
            let origin = AVAudioTime.hostTime(forSeconds: 1)
            store.startRecording(hostTime: origin)
            await drainMainQueue()
            #expect(window.openings.count == 1)
            window.hideLiveScore()
            recordNotes(store, origin: origin)
            await drainMainQueue()
            #expect(store.session.state == .recording)
            #expect(window.openings.count == 1)
            #expect(!window.isLiveScoreOpen)
            store.stopRecording(hostTime: origin + AVAudioTime.hostTime(forSeconds: 2))
            await drainMainQueue()
            #expect(window.updates.isEmpty)
        }
    }

    @Test(arguments: [LiveScoreMode.off, .mini, .full], [RecordingStartMode.firstNote, .immediate])
    func feedOnlyActivatesForEnabledModes(mode: LiveScoreMode, startMode: RecordingStartMode) throws {
        var template = Template.makeDefault()
        template.liveScoreMode = mode
        template.recordingStartMode = startMode
        let input = RecordingMIDIInput(template: template, resolvedPreset: nil, now: { Date() })
        let origin = AVAudioTime.hostTime(forSeconds: 1)
        var id: UUID?
        let publish: (RecordingMIDIInput.Result) -> Void = { result in
            if case .started(let start) = result { id = start.id }
        }
        input.control(.start(Date()), hostTime: origin, publish: publish)
        input.receive(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: origin + 1,
                      source: "Keys", play: { _ in }, publish: publish)
        var spare = LiveScoreFeed()
        input.drainLiveScore(id: try #require(id), into: &spare)
        #expect(spare.consume().map(\.note) == (mode == .off ? [] : [60]))
    }

    @Test(arguments: [SavePath.dialog, .automatic, .cancel])
    func finalRenderUsesSaveResolution(path: SavePath) async throws {
        try await withStore(mode: path == .automatic ? .auto : .dialog) { store, window in
            let origin = AVAudioTime.hostTime(forSeconds: 1)
            store.startRecording(hostTime: origin)
            recordNotes(store, origin: origin)
            store.stopRecording(hostTime: origin + AVAudioTime.hostTime(forSeconds: 2))
            await drainMainQueue()

            switch path {
            case .dialog: store.savePending(bpm: 60, timeSignature: .init(numerator: 3, denominator: 4))
            case .cancel: store.cancelSave()
            case .automatic: break
            }

            #expect(window.isLiveScoreOpen)
            #expect(window.openings.count == 1)
            let (bpm, item, score) = try finalFrame(window)
            let expectedBPM = path == .dialog ? 60 : 120
            #expect(bpm == expectedBPM)
            #expect(score.bpm == expectedBPM)
            #expect(score.measures.first?.notes.first?.duration == (path == .dialog ? "8" : "q"))
            #expect(score.timeSignature.numerator == (path == .dialog ? 3 : 4))
            #expect(item?.savedBPM == (path == .cancel ? nil : expectedBPM))
            #expect(item?.savedURLs.first == store.items.first?.savedURLs.first)
        }
    }

    enum SavePath: Equatable {
        case dialog, automatic, cancel
    }

    @Test func fullLiveFrameKeepsLatestSixteenMeasures() throws {
        let meter = MIDIFileWriter.commonTime
        var engine = LiveScoreEngine(measureLimit: 16)
        let events = (0..<24).flatMap { bar -> [LiveScoreFeed.Event] in
            let start = Double(bar * 2)
            return [
                .init(note: UInt8(60 + bar), velocity: 90, elapsedHostTime: AVAudioTime.hostTime(forSeconds: start), source: "Keys"),
                .init(note: UInt8(60 + bar), velocity: 0, elapsedHostTime: AVAudioTime.hostTime(forSeconds: start + 0.5), source: "Keys")
            ]
        }
        engine.ingest(events, dropped: 0, bpm: 120, meter: meter)
        let live = try decode(engine.liveJSON(bpm: 120, meter: meter))
        let final = try decode(finalJSON(events: events, savedBPM: 120, meter: meter))
        #expect(live.measures.count == 16)
        #expect(final.measures.count == 24)
        #expect(live.measures.last?.notes.first?.keys == final.measures.last?.notes.first?.keys)
    }

    @Test @MainActor func finalScorePreservesCloseSamePitchAttacksAcrossPortsBeforeAndAfterSave() async throws {
        try await withStore(mode: .dialog) { store, window in
            let origin = AVAudioTime.hostTime(forSeconds: 1)
            let offsets = [("A", 0.010, 0.040), ("B", 0.030, 0.050)]
            store.startRecording(hostTime: origin)
            for (source, start, _) in offsets {
                store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90),
                                  hostTime: origin + AVAudioTime.hostTime(forSeconds: start), source: source)
            }
            for (source, _, end) in offsets {
                store.receiveMIDI(.noteOff(channel: 0, note: 60),
                                  hostTime: origin + AVAudioTime.hostTime(forSeconds: end), source: source)
            }
            store.stopRecording(hostTime: origin + AVAudioTime.hostTime(forSeconds: 0.100))
            await drainMainQueue()

            let (_, pending, beforeSave) = try finalFrame(window)
            #expect(pending?.isSaved == false)
            store.savePending(bpm: 120, timeSignature: MIDIFileWriter.commonTime)
            let (_, saved, afterSave) = try finalFrame(window)
            #expect(saved?.savedURLs.count == 2)
            for score in [beforeSave, afterSave] {
                let notes = score.measures.flatMap { $0.notes + ($0.additionalVoices ?? []).flatMap { $0 } }
                    .filter { $0.keys == ["c/4"] && !$0.duration.hasSuffix("r") }
                #expect(notes.map(\.duration) == ["16", "16"])
            }
        }
    }

    private func recordNotes(_ store: RecordingStore, origin: UInt64) {
        store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: origin + 1, source: "Keys")
        store.receiveMIDI(.noteOff(channel: 0, note: 60), hostTime: origin + AVAudioTime.hostTime(forSeconds: 0.5),
                          source: "Keys")
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func withStore(mode: SettingsStore.SaveMode, startMode: RecordingStartMode = .immediate,
                           run: (RecordingStore, WindowDouble) async throws -> Void) async throws {
        let name = "impromptu.live-score-window-tests.\(UUID())"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let manager = TemplateManager(storageDirectory: directory.appendingPathComponent("Templates"),
                                      userDefaults: defaults)
        var template = manager.getDefault()
        template.liveScoreMode = .full
        template.recordingStartMode = startMode
        try manager.save(template)
        let window = WindowDouble()
        let store = RecordingStore(templateManager: manager, saveDirectory: directory.appendingPathComponent("Recordings"),
                                   saveMode: mode, liveScoreWindow: window)
        try await run(store, window)
    }

    private func finalFrame(_ window: WindowDouble) throws -> (Int, RecordingItem?, WindowScore) {
        let frame = try #require(window.updates.last)
        guard case .finished(let json, let bpm, let item) = frame else {
            throw CocoaError(.coderInvalidValue)
        }
        return (bpm, item, try decode(json))
    }

    private func decode(_ json: String) throws -> WindowScore {
        try JSONDecoder().decode(WindowScore.self, from: Data(json.utf8))
    }

    private struct WindowScore: Decodable {
        let bpm: Int
        let timeSignature: TimeSignature
        let measures: [Measure]

        struct Measure: Decodable {
            let notes: [Note]
            let additionalVoices: [[Note]]?

            struct Note: Decodable {
                let keys: [String]
                let duration: String
            }
        }
    }
}
