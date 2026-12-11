import Foundation
import PDFKit
import Testing
@testable import Impromptu

struct ScoreCleanupTests {
    private let meter = TimeSignature(numerator: 4, denominator: 4)

    @Test(arguments: ScoreCleanup.Grid.allCases)
    func snapsStartAndLengthAndKeepsShortNotes(grid: ScoreCleanup.Grid) throws {
        let expected: (start: UInt64, duration: UInt64, step: UInt64)
        switch grid {
        case .quarter: expected = (480, 480, 480)
        case .eighth: expected = (480, 720, 240)
        case .sixteenth: expected = (360, 600, 120)
        }

        let notes = try clean([note(64, 370, 650), note(65, 970, 1)], grid: grid)
        #expect(notes.map(\.startTick) == [expected.start, 960])
        #expect(notes.map(\.duration) == [expected.duration, expected.step])
    }

    @Test func midpointRoundsForwardAndUsesSuppliedPPQN() throws {
        let result = try #require(ScoreCleanup.clean(
            notes: [note(64, 120, 360)], timeSignature: meter, ppqn: 960, grid: .sixteenth
        ))
        #expect(result.notes.map(\.startTick) == [240])
        #expect(result.notes.map(\.duration) == [480])
        #expect(result.timeSignature == meter)

        let unsupportedPPQN: [UInt32] = [0, 481]
        for ppqn in unsupportedPPQN {
            #expect(ScoreCleanup.clean(notes: [], timeSignature: meter, ppqn: ppqn, grid: .sixteenth) == nil)
        }
    }

    @Test func snappingCanRoundPastTheLargestRawTick() throws {
        let notes = try clean([note(64, .max, .max)], grid: .quarter)
        #expect(notes.map(\.startTick) == [4_294_967_520])
        #expect(notes.map(\.duration) == [4_294_967_520])
    }

    @Test func staggeredAttacksBecomeAChordAndInputIsUnchanged() throws {
        let original = [note(67, 258, 180), note(59, 223, 240), note(64, 239, 239)]
        var input = original
        let notes = try clean(input)
        #expect(notes.map(\.startTick) == [240, 240, 240])
        #expect(notes.map(\.midiNote) == [59, 64, 67])
        #expect(notes.map(\.hand) == [.right, .right, .right])
        #expect(input == original)
        input.removeAll()
        #expect(notes.count == 3)
    }

    @Test func coalescesSamePitchOnsetsAndClipsOnlyToTheNextSamePitch() throws {
        let notes = try clean([
            note(60, 714, 241), note(60, 235, 241), note(60, 247, 955),
            note(61, 240, 953), note(62, 22, 241), note(62, 5, 725)
        ])
        let repeated = notes.filter { $0.midiNote == 60 }
        #expect(repeated.map(\.startTick) == [240, 720])
        #expect(repeated.map(\.duration) == [480, 240])
        #expect(notes.filter { $0.midiNote == 61 }.map(\.duration) == [960])
        #expect(notes.filter { $0.midiNote == 62 }.map(\.duration) == [720])
    }

    @Test func narrowChordUsesItsMedianAndPreviousHandPositions() throws {
        let first = try clean([note(69), note(54), note(59)])
        #expect(first.map(\.hand) == [.left, .left, .left])

        let following = try clean([note(56), note(57), note(58), note(83), note(60, 240), note(62, 240)])
        #expect(following.suffix(2).map(\.hand) == [.left, .left])
    }

    @Test func splitsWideChordAtItsLargestAdjacentGap() throws {
        let notes = try clean([note(90), note(46), note(72), note(42), note(87)])
        #expect(notes.map(\.midiNote) == [42, 46, 72, 87, 90])
        #expect(notes.map(\.hand) == [.left, .left, .right, .right, .right])
        #expect(ScoreCleanup.Hand.right.rawValue == 1)
        #expect(ScoreCleanup.Hand.left.rawValue == 2)

        let equalGaps = try clean([note(48), note(60), note(72)])
        #expect(equalGaps.map(\.hand) == [.left, .right, .right])
    }

    @Test func fifteenSemitonesStayTogetherAndSixteenSplit() throws {
        #expect(ScoreCleanup.handSpanSemitones == 15)
        let within = try clean([note(53), note(68)])
        let beyond = try clean([note(53), note(69)])
        #expect(within.map(\.hand) == [.right, .right])
        #expect(beyond.map(\.hand) == [.left, .right])
    }

    @Test func singleNotesUseUpdatedPositionsAndBreakTiesAtMiddleC() throws {
        let notes = try clean([note(48), note(72), note(60, 240), note(55, 480), note(50, 720)])
        #expect(notes.map(\.hand) == [.left, .right, .right, .right, .left])

        let lowerTie = try clean([note(46), note(70), note(58, 240)])
        #expect(lowerTie.last?.hand == .left)
    }

    @Test func aHandPositionFollowsTheMedianOfItsAssignedPitches() throws {
        let notes = try clean([note(40), note(41), note(52), note(76), note(59, 240)])
        #expect(notes.map(\.hand) == [.left, .left, .left, .right, .right])
    }

    @Test func rendererKeepsHandsAndDurationsAcrossOriginalBarlines() throws {
        let waltz = TimeSignature(numerator: 3, denominator: 4)
        let spans: [(pitch: UInt8, start: UInt32, end: UInt32)] = [
            (45, 1190, 1670), (70, 1204, 1684), (74, 1205, 1685),
            (76, 1206, 1926), (82, 2880, 3120)
        ]
        let events = spans.flatMap { note in
            [TickedMIDIEvent(event: .noteOn(channel: 0, note: note.pitch, velocity: 90), absoluteTick: note.start),
             TickedMIDIEvent(event: .noteOff(channel: 0, note: note.pitch), absoluteTick: note.end)]
        }.sorted { $0.absoluteTick < $1.absoluteTick }
        let result = try #require(ScoreCleanup.clean(notes: ScoreRenderer.extractNotes(from: events),
                                                     timeSignature: waltz, ppqn: ScoreRenderer.ppqn, grid: .eighth))
        let scores = try #require(ScoreRenderer.quantizedScore(cleaned: result, bpm: 120))
        let left = try #require(scores[.left])
        let right = try #require(scores[.right])
        try #require(left.segments.count == 3 && right.segments.count == 3)
        #expect(left.timeSignature == waltz)
        #expect(left.segments[0][0]?.first?.pitches == [45])
        #expect(left.segments[2].isEmpty)
        #expect(right.segments[2][0]?.first?.pitches == [82])

        let attack = try #require(right.segments[0][0]?.first)
        let continuation = try #require(right.segments[1][0]?.first)
        #expect(attack.pitches == [70, 74])
        #expect(attack.offset == 1200 && attack.ticks == 240 && attack.tieToNext)
        #expect(continuation.offset == 0 && continuation.ticks == 240 && continuation.tieFromPrevious)
        #expect(attack.tieID == continuation.tieID)
        #expect(right.segments[1][1]?.first?.pitches == [76])
        #expect(right.segments[1][1]?.first?.ticks == 480)
    }

    @Test func repeatedNotesOnOneChannelPairInOnsetOrder() {
        let events: [TickedMIDIEvent] = [
            .init(event: .noteOn(channel: 4, note: 60, velocity: 90), absoluteTick: 0),
            .init(event: .noteOn(channel: 4, note: 60, velocity: 90), absoluteTick: 120),
            .init(event: .noteOn(channel: 4, note: 60, velocity: 0), absoluteTick: 360),
            .init(event: .noteOff(channel: 4, note: 60), absoluteTick: 600)
        ]
        #expect(ScoreRenderer.extractNotes(from: events) == [note(60, 0, 360), note(60, 120, 480)])
    }

    @Test func ignoresUnmatchedOffsAndEndsEachPendingNoteAtLastEvent() {
        let events: [TickedMIDIEvent] = [
            .init(event: .noteOff(channel: 1, note: 60), absoluteTick: 0),
            .init(event: .noteOn(channel: 1, note: 60, velocity: 90), absoluteTick: 240),
            .init(event: .noteOff(channel: 2, note: 60), absoluteTick: 360),
            .init(event: .noteOn(channel: 1, note: 60, velocity: 90), absoluteTick: 480),
            .init(event: .controlChange(channel: 1, controller: 64, value: 0), absoluteTick: 540)
        ]
        #expect(ScoreRenderer.extractNotes(from: events) == [note(60, 240, 300), note(60, 480, 60)])
    }

    @Test func retainsBothOverlappingAttacksUnderAnotherSustainedPitch() throws {
        let events: [TickedMIDIEvent] = [
            .init(event: .noteOn(channel: 0, note: 64, velocity: 90), absoluteTick: 0),
            .init(event: .noteOn(channel: 0, note: 60, velocity: 90), absoluteTick: 240),
            .init(event: .noteOn(channel: 1, note: 60, velocity: 90), absoluteTick: 480),
            .init(event: .noteOff(channel: 1, note: 60), absoluteTick: 720),
            .init(event: .noteOff(channel: 0, note: 60), absoluteTick: 960),
            .init(event: .noteOff(channel: 0, note: 64), absoluteTick: 1440)
        ]
        let score = ScoreRenderer.quantizedScore(events: events, bpm: 120, timeSignature: meter)
        let measure = try #require(score.segments.first)
        let middleCs = measure.values.flatMap { $0 }.filter { $0.pitches == [60] }
        #expect(middleCs.map(\.offset).sorted() == [240, 480])
    }

    @Test func keepsOneGridCellForPairedNotesWithIdenticalStartAndEnd() throws {
        let events: [TickedMIDIEvent] = [
            .init(event: .noteOn(channel: 0, note: 67, velocity: 90), absoluteTick: 0),
            .init(event: .noteOn(channel: 0, note: 60, velocity: 90), absoluteTick: 125),
            .init(event: .noteOff(channel: 0, note: 60), absoluteTick: 125),
            .init(event: .noteOff(channel: 0, note: 67), absoluteTick: 960)
        ]
        let score = ScoreRenderer.quantizedScore(events: events, bpm: 120, timeSignature: meter)
        let measure = try #require(score.segments.first)
        let middleC = try #require(measure.values.flatMap { $0 }.first { $0.pitches == [60] })
        #expect(middleC.offset == 120)
        #expect(middleC.ticks == 120)
    }

    private func note(_ pitch: UInt8, _ start: UInt32 = 0, _ duration: UInt32 = 240) -> ScoreRenderer.RawNote {
        .init(startTick: start, duration: duration, midiNote: pitch)
    }

    private func clean(_ notes: [ScoreRenderer.RawNote], grid: ScoreCleanup.Grid = .eighth) throws -> [ScoreCleanup.Note] {
        let result = try #require(ScoreCleanup.clean(notes: notes, timeSignature: meter, ppqn: 480, grid: grid))
        return result.notes
    }
}

@MainActor
struct FileScoreStateTests {
    @Test func samePitchAcrossChannelsSurvivesInBothPresentationsAndExports() async throws {
        let events: [TickedMIDIEvent] = [
            .init(event: .noteOn(channel: 0, note: 60, velocity: 90), absoluteTick: 0),
            .init(event: .noteOn(channel: 1, note: 60, velocity: 90), absoluteTick: 240),
            .init(event: .noteOff(channel: 1, note: 60), absoluteTick: 480),
            .init(event: .noteOff(channel: 0, note: 60), absoluteTick: 720)
        ]
        let midi = MIDIFileWriter.buildSMFFromTicks(tickEvents: events, ppqn: 480, bpm: 120)
        let file = try MIDIFileReader.parse(data: midi)
        let notes = ScoreRenderer.extractNotes(from: file.tickEvents)
        #expect(notes.map(\.startTick) == [0, 240])
        #expect(notes.map(\.duration) == [720, 240])

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = FileScoreState(defaults: defaults)
        state.load(file)
        let original = try #require(state.presentation)
        let measure = try #require(original.treble.segments.first)
        #expect(measure[0]?.first?.offset == 0)
        #expect(measure[0]?.dropFirst().first?.offset == 240)
        #expect(try middleCDurations(in: original) == ["240", "240"])

        state.select(.eighth)
        let cleaned = try #require(state.presentation)
        #expect(cleaned.treble.segments.first?[0]?.map(\.offset) == [0, 240])
        #expect(try middleCDurations(in: cleaned) == ["240", "240"])
        for presentation in [original, cleaned] {
            let object = try #require(JSONSerialization.jsonObject(with: Data(presentation.json.utf8)) as? [String: Any])
            let measures = try #require(object["measures"] as? [[String: Any]])
            let measure = try #require(measures.first)
            let primary = try #require(measure["notes"] as? [[String: Any]])
            let additional = measure["additionalVoices"] as? [[[String: Any]]] ?? []
            let attacks = (primary + additional.flatMap { $0 }).filter { $0["keys"] as? [String] == ["c/4"] }
            #expect(attacks.count == 2)
        }
        let pdf = try await ScorePDFExporter.pdf(json: original.json, title: "Take")
        let document = try #require(PDFDocument(data: pdf))
        #expect(document.pageCount == 1)
    }

    @Test func shortRepeatedNotesUnderSustainSurviveQuantizationAndBothExports() async throws {
        let events: [TickedMIDIEvent] = [
            .init(event: .noteOn(channel: 0, note: 67, velocity: 90), absoluteTick: 0),
            .init(event: .noteOn(channel: 0, note: 60, velocity: 90), absoluteTick: 120),
            .init(event: .noteOn(channel: 1, note: 60, velocity: 90), absoluteTick: 240),
            .init(event: .noteOff(channel: 0, note: 60), absoluteTick: 270),
            .init(event: .noteOff(channel: 1, note: 60), absoluteTick: 480),
            .init(event: .noteOff(channel: 0, note: 67), absoluteTick: 960)
        ]
        let file = try MIDIFileReader.parse(data: MIDIFileWriter.buildSMFFromTicks(
            tickEvents: events, ppqn: 480, bpm: 120
        ))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = FileScoreState(defaults: defaults)
        state.load(file)
        let original = try #require(state.presentation)
        let basicCs = try #require(original.treble.segments.first).values.flatMap { $0 }
            .filter { $0.pitches == [60] }.sorted { $0.offset < $1.offset }
        #expect(basicCs.map(\.offset) == [120, 240])
        #expect(basicCs.map(\.ticks) == [120, 240])

        state.select(.eighth)
        let cleaned = try #require(state.presentation)
        let bass = try #require(cleaned.bass)
        let cleanedCs = [cleaned.treble, bass].flatMap { $0.segments }
            .flatMap { $0.values.flatMap { $0 } }.filter { $0.pitches == [60] }
        #expect(cleanedCs.map(\.offset) == [240, 240])
        #expect(cleanedCs.map(\.ticks) == [240, 240])
        #expect(try middleCDurations(in: original) == ["120", "240"])
        #expect(try middleCDurations(in: cleaned) == ["240", "240"])

        for presentation in [original, cleaned] {
            let json = try #require(JSONSerialization.jsonObject(with: Data(presentation.json.utf8)) as? [String: Any])
            let measures = (json["measures"] as? [[String: Any]] ?? [])
                + (json["bassMeasures"] as? [[String: Any]] ?? [])
            let attacks = measures.flatMap { measure -> [[String: Any]] in
                let primary = measure["notes"] as? [[String: Any]] ?? []
                let otherVoices = measure["additionalVoices"] as? [[[String: Any]]] ?? []
                return primary + otherVoices.flatMap { $0 }
            }.filter { $0["keys"] as? [String] == ["c/4"] }
            #expect(attacks.count == 2)
            let pdf = try await ScorePDFExporter.pdf(json: presentation.json, title: "Take")
            #expect(PDFDocument(data: pdf)?.pageCount == 1)
        }
    }

    private func middleCDurations(in presentation: FileScoreState.Presentation) throws -> [String] {
        let xml = try XMLDocument(xmlString: presentation.musicXML(title: "Take"), options: [])
        return try xml.nodes(forXPath: "//note[pitch/step='C' and pitch/octave='4']/duration")
            .compactMap(\.stringValue)
    }

    @Test func cleaningAndRestoringSwitchBothExportSourcesAndKeepMIDIIntact() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = FileScoreState(defaults: defaults)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("take.mid")
        let midi = makeMIDI()
        try midi.write(to: url)
        state.load(try MIDIFileReader.parse(url: url))

        let original = try #require(state.presentation)
        #expect(state.appliedGrid == nil)
        #expect(original.bass == nil)
        state.clean()
        let cleaned = try #require(state.presentation)
        #expect(state.appliedGrid == .eighth)
        #expect(cleaned.bass != nil)
        #expect(try jsonContainsBass(cleaned.json))
        #expect(cleaned.musicXML(title: "Take").contains("<staff>2</staff>"))
        #expect(cleaned.musicXML(title: "Take") != original.musicXML(title: "Take"))

        state.restore()
        let restored = try #require(state.presentation)
        #expect(restored.json == original.json)
        #expect(try !jsonContainsBass(restored.json))
        #expect(restored.musicXML(title: "Take") == original.musicXML(title: "Take"))
        #expect(try Data(contentsOf: url) == midi)
    }

    @Test func preferenceIsSharedButReopenedWindowsStartUncleaned() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = try MIDIFileReader.parse(data: makeMIDI())
        let first = FileScoreState(defaults: defaults)
        #expect(first.preferredGrid == .eighth)
        first.load(file)
        first.select(.sixteenth)
        first.load(file)
        #expect(first.appliedGrid == .sixteenth)

        let next = FileScoreState(defaults: try #require(UserDefaults(suiteName: suite)))
        next.load(file)
        #expect(next.appliedGrid == nil)
        #expect(next.presentation?.bass == nil)
        #expect(next.preferredGrid == .sixteenth)
        next.clean()
        #expect(next.appliedGrid == .sixteenth)
        next.restore()
        #expect(next.preferredGrid == .sixteenth)
    }

    @Test func cleanupScalesImportedPPQNWithoutLengtheningShortNotes() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = FileScoreState(defaults: defaults)
        state.load(try MIDIFileReader.parse(data: makeMIDI(ppqn: 120)))
        state.clean()
        let bass = try #require(state.presentation?.bass)
        #expect(bass.segments.first?[0]?.first?.offset == 240)
        #expect(bass.segments.first?[0]?.first?.ticks == 240)
    }

    private func makeMIDI(ppqn: UInt16 = 480) -> Data {
        let start = UInt32(ppqn / 2)
        let events = [UInt8(43), UInt8(72)].flatMap { pitch in
            [
                TickedMIDIEvent(event: .noteOn(channel: 0, note: pitch, velocity: 90), absoluteTick: start),
                TickedMIDIEvent(event: .noteOff(channel: 0, note: pitch), absoluteTick: start + 3)
            ]
        }
        return MIDIFileWriter.buildSMFFromTicks(tickEvents: events, ppqn: ppqn, bpm: 120)
    }

    private func jsonContainsBass(_ json: String) throws -> Bool {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return object?["bassMeasures"] != nil
    }
}
