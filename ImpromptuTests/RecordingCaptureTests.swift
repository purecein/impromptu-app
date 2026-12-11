import Combine
import CoreMIDI
import Foundation
import os
import Testing
@testable import Impromptu

struct RecordingCaptureTests {
    @Test func formatsSessionCardForMeteredAndFreeTempo() {
        var template = Template.makeDefault()
        template.timeSignature = TimeSignature(numerator: 3, denominator: 4)
        template.metronomeEnabled = true
        let bpm = String(localized: "templates.list.bpm \(120)")
        let adjusted = String(localized: "studio.session.adjusted_bpm \(128)")
        let on = String(localized: "studio.session.metronome.on")
        let off = String(localized: "studio.session.metronome.off")
        let freeTempo = String(localized: "templates.free_tempo")
        let dls = String(localized: "templates.soundfont.dls")

        #expect(SessionSummary.tempoLine(for: template, effectiveTempo: 120) == "\(bpm) · 3/4 · \(on)")
        #expect(SessionSummary.tempoLine(for: template, effectiveTempo: 128) == "\(adjusted) · 3/4 · \(on)")
        #expect(adjusted.contains("●"))
        #expect(SessionSummary.presetLine(for: SoundFontPresetResolver.dls(for: template.tracks[0].preset)) == "\(dls) · Acoustic Grand Piano")
        template.metronomeEnabled = false
        #expect(SessionSummary.tempoLine(for: template, effectiveTempo: 120) == "\(bpm) · 3/4 · \(off)")
        template.tempo.isFreeTempo = true
        #expect(SessionSummary.tempoLine(for: template, effectiveTempo: 120) == "\(freeTempo) · \(bpm)")
        #expect(SessionSummary.tempoLine(for: template, effectiveTempo: 128) == "\(freeTempo) · \(adjusted)")
        #expect(SessionSummary.meter(for: template) == "—")

        let start = Date(timeIntervalSince1970: 100)
        #expect(SessionSummary.elapsed(from: start, to: start.addingTimeInterval(-1)) == "00:00")
        #expect(SessionSummary.elapsed(from: start, to: start.addingTimeInterval(62.9)) == "01:02")
    }

    @Test func mapsSessionStatusTextAndSymbols() {
        let idle = SessionStatus(state: .idle)
        let waiting = SessionStatus(state: .waitingForFirstNote)
        let recording = SessionStatus(state: .recording)
        #expect(idle.title.key == "studio.status.idle")
        #expect(waiting.title.key == "studio.status.waiting_for_first_note")
        #expect(recording.title.key == "studio.status.recording")
        #expect(Set([idle.symbol, waiting.symbol, recording.symbol]).count == 3)
    }

    @Test @MainActor func usesSelectedTemplateForUIAndRejectsChangesAsSoonAsCaptureStarts() async throws {
        try await withStore(mode: .dialog) { store, manager, _, _ in
            let initial = manager.getDefault()
            var next = Template.makeDefault()
            next.name = "Waltz"
            next.tempo.bpm = 93
            try manager.save(next)
            next.isDefault = false
            #expect(store.selectTemplate(id: next.id))
            #expect(store.currentTemplate == next)
            store.performRecordingAction(displayedSessionID: nil)

            // The UI still renders idle until main-queue delivery, but the callback lock already owns a capture.
            #expect(store.session.state == .idle)
            #expect(!store.selectTemplate(id: initial.id))
            await drainMainQueue()
            #expect(store.session.template == next)
            #expect(!store.selectTemplate(id: initial.id))
        }
    }

    @Test @MainActor func immediateMIDIStartSeesSelectionAndCommittedEdit() async throws {
        try await withStore(mode: .dialog) { store, manager, _, _ in
            let source = "Keyboard"
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [
                source: .init(start: .init(kind: .cc, number: 36), stop: .init(kind: .cc, number: 38))
            ])
            let play = MIDIEvent.controlChange(channel: 0, controller: 36, value: 127)
            let stop = MIDIEvent.controlChange(channel: 0, controller: 38, value: 127)
            var selected = Template.makeDefault()
            selected.name = "Jazz"
            selected.tempo.bpm = 72
            try manager.save(selected)
            selected.isDefault = false
            #expect(store.selectTemplate(id: selected.id))
            store.receiveMIDI(play, hostTime: 100, source: source)
            await drainMainQueue()
            #expect(store.session.template == selected)
            store.receiveMIDI(stop, hostTime: 200, source: source)
            await drainMainQueue()

            selected.tempo.bpm = 84
            selected.tracks[0].preset = .init(fontId: "builtin:dls", bank: 0, program: 10, name: "Music Box")
            try manager.save(selected)
            store.receiveMIDI(play, hostTime: 300, source: source)
            // A queued start must retain its snapshot without restoring a deleted selection.
            let initial = manager.getDefault()
            try manager.delete(selected.id)
            #expect(store.currentTemplate == initial)
            await drainMainQueue()
            #expect(store.session.template == selected)
            #expect(store.currentTemplate == initial)
            store.receiveMIDI(stop, hostTime: 400, source: source)
            store.receiveMIDI(play, hostTime: 500, source: source)
            await drainMainQueue()
            #expect(store.session.template == initial)
        }
    }

    @Test @MainActor func appliesLivePresetsOnLaunchSelectionEditAndDeletion() async throws {
        var applied: [PresetRef] = []
        try await withStore(mode: .dialog, applyLivePreset: { applied.append($0) }) { store, manager, _, _ in
            let initial = manager.getDefault()
            let initialPreset = initial.tracks[0].preset
            #expect(applied == [initialPreset])

            var selected = Template.makeDefault()
            selected.name = "Music Box"
            selected.tracks[0].preset = .init(fontId: "builtin:dls", bank: 0, program: 10, name: "Music Box")
            try manager.save(selected)
            let selectedPreset = selected.tracks[0].preset
            #expect(applied == [initialPreset])
            #expect(store.selectTemplate(id: selected.id))
            selected.tracks[0].preset = .init(fontId: "builtin:dls", bank: 0, program: 11, name: "Vibraphone")
            try manager.save(selected)
            #expect(applied == [initialPreset, selectedPreset, selected.tracks[0].preset])

            try manager.delete(selected.id)
            #expect(store.currentTemplate == initial)
            #expect(applied == [initialPreset, selectedPreset, selected.tracks[0].preset, initialPreset])
        }
    }

    @Test @MainActor func newStoreStartsFromDefaultAndOrdersRemainingTemplatesByCreation() async throws {
        try await withStore(mode: .dialog) { store, manager, directory, _ in
            let original = manager.getDefault()
            let second = Template.makeDefault()
            let third = Template.makeDefault()
            try manager.save(second)
            try manager.save(third)
            #expect(store.selectTemplate(id: second.id))
            try manager.setDefault(third.id)
            #expect(manager.orderedTemplates.map(\.id) == [third.id, original.id, second.id])
            #expect(store.currentTemplateID == second.id)

            let reopened = RecordingStore(templateManager: manager, saveDirectory: directory, saveMode: .dialog)
            #expect(reopened.currentTemplateID == third.id)
        }
    }

    @Test func excludesTriggerPressesAndReleasesBySource() throws {
        let track = Template.makeDefault().tracks[0]
        let triggers = SettingsStore.DeviceTriggers(
            start: .init(kind: .note, number: 60), stop: .init(kind: .cc, number: 20)
        )
        var capture = RecordingCapture(startHostTime: 100, track: track,
                                       exclusions: ["A": RecordingExclusions(triggers: triggers)])
        let events: [MIDIEvent] = [
            .noteOn(channel: 2, note: 60, velocity: 90), .noteOff(channel: 2, note: 60),
            .noteOn(channel: 2, note: 60, velocity: 0),
            .controlChange(channel: 2, controller: 20, value: 127),
            .controlChange(channel: 2, controller: 20, value: 0),
            .controlChange(channel: 2, controller: 64, value: 127),
            .controlChange(channel: 2, controller: 64, value: 0),
            .noteOn(channel: 2, note: 61, velocity: 90), .noteOff(channel: 2, note: 61)
        ]
        for (index, event) in events.enumerated() {
            capture.append(event, hostTime: 101 + UInt64(index), source: "A")
        }
        capture.append(events[0], hostTime: 101, source: "B")
        capture.append(events[3], hostTime: 102, source: "B")
        let tracks = capture.finishedTracks(stopHostTime: 120)
        let first = try parse(try #require(tracks["A"]), start: capture.startHostTime)
        let second = try parse(try #require(tracks["B"]), start: capture.startHostTime)

        #expect(first.tickEvents.count == 5) // PC, two CC64 events and the playable note pair.
        #expect(noteNumbers(first) == [61, 61])
        #expect(controllerNumbers(first) == [64, 64])
        #expect(noteNumbers(second) == [60, 60])
        #expect(controllerNumbers(second) == [20])
    }

    @Test func normalizesEveryMessageAndKeepsSharedZeroAcrossDevices() throws {
        var track = Template.makeDefault().tracks[0]
        track.preset.program = 37
        let start: UInt64 = 100
        let noteTime = start + hostTicks(forNanoseconds: 500_250_000)
        var capture = RecordingCapture(startHostTime: start, track: track)
        capture.append(.noteOn(channel: 2, note: 59, velocity: 1), hostTime: start - 1, source: "Before")
        capture.append(.noteOn(channel: 9, note: 60, velocity: 0), hostTime: start, source: "ZeroVelocity")
        capture.append(.controlChange(channel: 9, controller: 64, value: 127), hostTime: noteTime, source: "CCOnly")
        capture.append(.controlChange(channel: 2, controller: 0, value: 42), hostTime: start, source: "A")
        capture.append(.controlChange(channel: 2, controller: 32, value: 15), hostTime: start, source: "A")
        capture.append(.controlChange(channel: 2, controller: 64, value: 127), hostTime: start + hostTicks(forNanoseconds: 100_500_000), source: "A")
        capture.append(.pitchBend(channel: 9, value: 8400), hostTime: start + hostTicks(forNanoseconds: 200_500_000), source: "A")
        capture.append(.aftertouch(channel: 2, pressure: 12), hostTime: noteTime, source: "A")
        capture.append(.noteOn(channel: 9, note: 65, velocity: 85), hostTime: noteTime, source: "A")
        capture.append(.programChange(channel: 9, program: 17), hostTime: noteTime + 1, source: "A")
        capture.append(.noteOn(channel: 2, note: 70, velocity: 80), hostTime: noteTime, source: "B")
        let tracks = capture.finishedTracks(stopHostTime: noteTime + hostTicks(forNanoseconds: 100_000_000))
        #expect(Set(tracks.keys) == ["A", "B"])

        for source in ["A", "B"] {
            let result = try parse(try #require(tracks[source]), start: start)
            #expect(result.ppqn == 480)
            #expect(result.tickEvents.count == (source == "A" ? 7 : 3))
            #expect(result.tickEvents.allSatisfy { channel(of: $0.event) == 0 })
            let first = try #require(result.tickEvents.first)
            #expect(first.absoluteTick == 0)
            guard case .programChange(channel: 0, program: 37) = first.event else {
                Issue.record("Expected the template program change at the head of \(source)")
                continue
            }
            let note = try #require(result.tickEvents.first {
                if case .noteOn = $0.event { return true }
                return false
            })
            #expect(note.absoluteTick == 480)
            #expect(controllerNumbers(result) == (source == "A" ? [64] : []))
        }
    }

    @Test func usesTheConfiguredOutputChannelForProgramAndNotes() throws {
        var track = Template.makeDefault().tracks[0]
        track.channel = 16
        var capture = RecordingCapture(startHostTime: 100, track: track)
        capture.append(.noteOn(channel: 2, note: 60, velocity: 70), hostTime: 100, source: "A")
        let events = try #require(capture.finishedTracks(stopHostTime: 120)["A"])
        let result = try parse(events, start: capture.startHostTime)
        #expect(result.tickEvents.count == 3)
        #expect(result.tickEvents.allSatisfy { channel(of: $0.event) == 15 })
    }

    @Test func metronomeGridUsesDenominatorAndMeterAccents() throws {
        let meters: [(Int, Int, Double, [MetronomeGrid.Accent])] = [
            (4, 4, 0.5, [.downbeat, .ordinary, .ordinary, .ordinary]),
            (3, 4, 0.5, [.downbeat, .ordinary, .ordinary]),
            (6, 8, 0.25, [.downbeat, .ordinary, .ordinary, .secondary, .ordinary, .ordinary]),
            (7, 8, 0.25, [.downbeat, .ordinary, .ordinary, .ordinary, .ordinary, .ordinary, .ordinary]),
            (2, 2, 1.0, [.downbeat, .ordinary])
        ]
        for (numerator, denominator, interval, accents) in meters {
            var template = Template.makeDefault()
            template.metronomeEnabled = true
            template.timeSignature = TimeSignature(numerator: numerator, denominator: denominator)
            let grid = try #require(MetronomeGrid(template: template, origin: 100))
            #expect(grid.beatInterval == interval)
            #expect(grid.hostTime(forBeat: 1) == 100 + hostTicks(forNanoseconds: UInt64(interval * 1e9)))
            #expect((0..<numerator).map { grid.accent(forBeat: $0) } == accents)
            #expect(grid.accent(forBeat: numerator) == .downbeat)
        }
    }

    @Test func metronomeHostScheduleHasNoSampleDriftAcrossOneMinute() throws {
        var template = Template.makeDefault()
        template.metronomeEnabled = true
        let origin: UInt64 = 10_000_001
        let grid = try #require(MetronomeGrid(template: template, origin: origin))
        for index in 0...120 {
            let elapsedTicks = grid.hostTime(forBeat: index) - origin
            let sample = Int((Double(elapsedTicks) / MetronomeGrid.hostTicksPerSecond * 48_000).rounded())
            #expect(sample == index * 24_000)
        }
    }

    @Test func metronomeBarLookupHonorsRoundedHostBoundaries() throws {
        var template = Template.makeDefault()
        template.metronomeEnabled = true
        template.timeSignature = TimeSignature(numerator: 3, denominator: 4)
        let origin: UInt64 = 1_000
        let grid = try #require(MetronomeGrid(template: template, origin: origin))
        let firstBar = origin + hostTicks(forNanoseconds: 1_500_000_000)
        let note = origin + hostTicks(forNanoseconds: 2_300_000_000)
        #expect(grid.barStart(containing: note) == firstBar)
        #expect(grid.barStart(containing: origin + 1) == origin)
        #expect(grid.barStart(containing: firstBar - 1) == origin)
        #expect(grid.barStart(containing: firstBar) == firstBar)

        template.tempo.bpm = 137
        let fractional = try #require(MetronomeGrid(template: template, origin: origin))
        let roundedBoundary = fractional.hostTime(forBeat: 9)
        #expect(fractional.barStart(containing: roundedBoundary) == roundedBoundary)
        #expect(fractional.barStart(containing: roundedBoundary - 1) == fractional.hostTime(forBeat: 6))
    }

    @Test @MainActor func alignedFirstNoteSeedsCCAtTheSharedBarStart() async throws {
        var grids: [MetronomeGrid?] = []
        try await withStore(mode: .auto, setMetronomeGrid: { grids.append($0) }) { store, manager, _, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            template.metronomeEnabled = true
            template.timeSignature = TimeSignature(numerator: 3, denominator: 4)
            try manager.save(template)
            let origin: UInt64 = 1_000
            let firstNote = origin + hostTicks(forNanoseconds: 2_300_000_000)
            let secondNote = origin + hostTicks(forNanoseconds: 2_550_500_000)
            store.startRecording(hostTime: origin)
            store.receiveMIDI(.controlChange(channel: 0, controller: 64, value: 127), hostTime: origin + 20, source: "A")
            store.receiveMIDI(.controlChange(channel: 0, controller: 1, value: 55), hostTime: origin + 30, source: "B")
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            let armedGrid = try #require(grids.first ?? nil)
            #expect(armedGrid.origin == origin)

            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: firstNote, source: "A")
            store.receiveMIDI(.noteOn(channel: 0, note: 59, velocity: 100), hostTime: firstNote - 1, source: "A")
            store.receiveMIDI(.noteOn(channel: 0, note: 62, velocity: 100), hostTime: secondNote, source: "B")
            store.stopRecording(hostTime: secondNote + hostTicks(forNanoseconds: 100_000_000))
            await drainMainQueue()
            #expect(grids == [armedGrid, armedGrid, nil])

            let urls = try #require(store.items.first?.savedURLs)
            #expect(urls.count == 2)
            for (source, controller, expectedNote, tick): (String, UInt8, UInt8, UInt32) in [
                ("A", 64, 60, 768), ("B", 1, 62, 1_008)
            ] {
                let url = try #require(urls.first { $0.lastPathComponent.hasSuffix("_\(source).mid") })
                let parsed = try MIDIFileReader.parse(url: url)
                #expect(noteNumbers(parsed) == [expectedNote, expectedNote])
                #expect(controllerNumbers(parsed) == [controller])
                #expect(parsed.tickEvents.dropFirst().first?.absoluteTick == 0)
                #expect(parsed.tickEvents.dropFirst(2).first?.absoluteTick == tick)
            }
        }
    }

    @Test(arguments: [false, true])
    @MainActor func immediateAndFreeTempoKeepTheirOrigins(freeTempo: Bool) async throws {
        var grids: [MetronomeGrid?] = []
        try await withStore(mode: .dialog, setMetronomeGrid: { grids.append($0) }) { store, manager, _, _ in
            var template = manager.getDefault()
            template.metronomeEnabled = true
            template.tempo.isFreeTempo = freeTempo
            template.recordingStartMode = freeTempo ? .firstNote : .immediate
            try manager.save(template)
            let trigger: UInt64 = 100
            let note = trigger + hostTicks(forNanoseconds: 500_500_000)
            store.startRecording(hostTime: trigger)
            await drainMainQueue()
            #expect(store.session.state == (freeTempo ? .waitingForFirstNote : .recording))
            if freeTempo { #expect(grids == [nil]) }
            else { #expect(grids.first.flatMap { $0 }?.origin == trigger) }
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: note, source: "A")
            store.stopRecording(hostTime: note + hostTicks(forNanoseconds: 100_000_000))
            await drainMainQueue()

            let item = try #require(store.items.first)
            guard case .unsaved(let tracks, let fileOrigin) = item.state else {
                Issue.record("Expected a take with its original host time")
                return
            }
            #expect(fileOrigin == (freeTempo ? note : trigger))
            let parsed = try parse(try #require(tracks["A"]), start: fileOrigin)
            #expect(parsed.tickEvents.dropFirst().first?.absoluteTick == (freeTempo ? 0 : 480))
            if freeTempo { #expect(grids.allSatisfy { $0 == nil }) }
        }
    }

    @Test @MainActor func metronomeStopsOnWaitingCancellationAndTermination() async throws {
        var grids: [MetronomeGrid?] = []
        try await withStore(mode: .dialog, setMetronomeGrid: { grids.append($0) }) { store, manager, _, _ in
            var template = manager.getDefault()
            template.metronomeEnabled = true
            template.recordingStartMode = .firstNote
            try manager.save(template)
            store.startRecording(hostTime: 100)
            store.stopRecording(hostTime: 200)
            await drainMainQueue()
            #expect(grids.count == 2)
            #expect(grids[0]?.origin == 100)
            #expect(grids[1] == nil)
            store.startRecording(hostTime: 300)
            await drainMainQueue()
            store.prepareForTermination()
            #expect(grids.count == 4)
            #expect(grids[2]?.origin == 300)
            #expect(grids[3] == nil)
        }
    }

    @Test @MainActor func metronomeVolumePersistsMuteInIsolatedDefaults() throws {
        let name = "net.ceinfactory.app.impromptu.metronome-tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.metronomeVolume == 0.7)
        settings.setMetronomeVolume(0.35)
        #expect(SettingsStore(defaults: defaults).metronomeVolume == 0.35)
        settings.setMetronomeVolume(-1)
        #expect(SettingsStore(defaults: defaults).metronomeVolume == 0)
        settings.setMetronomeVolume(2)
        #expect(SettingsStore(defaults: defaults).metronomeVolume == 1)
    }

    @Test @MainActor func firstNoteWritesLastPedalValueBeforeTheNoteAtSharedTickZero() async throws {
        let firstNoteDate = Date(timeIntervalSince1970: 1_700_000_003)
        try await withStore(mode: .auto, now: { firstNoteDate }) { store, manager, _, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            template.metronomeEnabled = false
            try manager.save(template)
            store.startRecording(hostTime: 100, startedAt: firstNoteDate.addingTimeInterval(-3))
            await drainMainQueue()
            let waitingID = try #require(store.activeRecordingID)
            #expect(store.session.state == .waitingForFirstNote)
            #expect(store.session.startedAt == nil)

            for (offset, value): (Int, UInt8) in [0, 56, 127].enumerated() {
                store.receiveMIDI(.controlChange(channel: 2, controller: 64, value: value),
                                  hostTime: 120 + UInt64(offset), source: "A")
            }
            store.receiveMIDI(.controlChange(channel: 7, controller: 64, value: 32), hostTime: 125, source: "B")
            store.receiveMIDI(.controlChange(channel: 3, controller: 64, value: 127), hostTime: 130, source: "CCOnly")

            let first = 100 + hostTicks(forNanoseconds: 3_000_000_000)
            let second = first + hostTicks(forNanoseconds: 500_500_000)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 100), hostTime: first, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .recording)
            #expect(store.session.startedAt == firstNoteDate)
            #expect(store.activeRecordingID == waitingID)
            store.receiveMIDI(.noteOn(channel: 7, note: 62, velocity: 80), hostTime: second, source: "B")
            store.stopRecording(hostTime: second + hostTicks(forNanoseconds: 100_000_000))
            await drainMainQueue()

            let urls = try #require(store.items.first?.savedURLs)
            #expect(urls.count == 2)
            let a = try #require(urls.first { $0.lastPathComponent.hasSuffix("_A.mid") })
            let b = try #require(urls.first { $0.lastPathComponent.hasSuffix("_B.mid") })
            for (url, pedal, noteNumber, tick): (URL, UInt8, UInt8, UInt32) in [(a, 127, 60, 0), (b, 32, 62, 480)] {
                let take = try MIDIFileReader.parse(url: url)
                #expect(take.ppqn == 480)
                #expect(take.tickEvents.count == 4)
                let cc = try #require(take.tickEvents.dropFirst().first)
                let note = try #require(take.tickEvents.dropFirst(2).first)
                #expect(cc.absoluteTick == 0)
                #expect(note.absoluteTick == tick)
                guard case .controlChange(channel: 0, controller: 64, value: let value) = cc.event,
                      case .noteOn(channel: 0, note: let number, velocity: _) = note.event else {
                    Issue.record("Expected the buffered pedal before the first note")
                    continue
                }
                #expect(value == pedal)
                #expect(number == noteNumber)
            }
        }
    }

    @Test @MainActor func armedMIDIExcludesTransportKnobAndNonControllerEventsButStillPlaysLive() async throws {
        try await withStore(mode: .auto) { store, manager, _, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: ["Disabled"], learningTarget: nil, triggers: [
                "A": .init(start: .init(kind: .note, number: 40), stop: .init(kind: .cc, number: 20), bpmKnobCC: 21)
            ])
            let play = MIDIEvent.noteOn(channel: 2, note: 40, velocity: 100)
            store.receiveMIDI(play, hostTime: 100, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 55, velocity: 100), hostTime: 101, source: "Disabled")
            store.receiveMIDI(.noteOn(channel: 2, note: 54, velocity: 100), hostTime: 99, source: "A")
            let waitingEvents: [MIDIEvent] = [
                play,
                .noteOff(channel: 2, note: 40),
                .controlChange(channel: 2, controller: 20, value: 0),
                .controlChange(channel: 2, controller: 21, value: 89),
                .controlChange(channel: 2, controller: 0, value: 4),
                .noteOn(channel: 2, note: 60, velocity: 0),
                .noteOff(channel: 2, note: 60),
                .pitchBend(channel: 2, value: 9_000),
                .aftertouch(channel: 2, pressure: 80)
            ]
            var liveEvents: [String] = []
            for (index, event) in waitingEvents.enumerated() {
                store.receiveMIDI(event, hostTime: 110 + UInt64(index), source: "A") {
                    liveEvents.append($0.debugDescription)
                }
            }
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            #expect(liveEvents == waitingEvents.map(\.debugDescription))

            store.receiveMIDI(.noteOn(channel: 2, note: 64, velocity: 90), hostTime: 200, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 250, source: "A")
            await drainMainQueue()
            let result = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(noteNumbers(result) == [64, 64])
            #expect(result.tickEvents.count == 3)
            #expect(result.tickEvents.dropFirst().first?.absoluteTick == 0)
        }
    }

    @Test @MainActor func firstNoteUsesSelectedAndEditedTemplateWithBufferedControllers() async throws {
        try await withStore(mode: .auto) { store, manager, _, _ in
            var original = manager.getDefault()
            original.recordingStartMode = .firstNote
            try manager.save(original)
            var selected = original
            selected.id = UUID()
            selected.name = "New"
            selected.isDefault = false
            selected.tempo.bpm = 87
            try manager.save(selected)

            store.startRecording(hostTime: 100)
            store.receiveMIDI(.controlChange(channel: 1, controller: 64, value: 127), hostTime: 110, source: "A")
            store.receiveMIDI(.controlChange(channel: 1, controller: 70, value: 82), hostTime: 112, source: "A")
            await drainMainQueue()
            let id = try #require(store.activeRecordingID)
            #expect(store.selectTemplate(id: selected.id))
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            #expect(store.session.template == selected)
            #expect(store.activeRecordingID == id)

            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                                    triggers: ["A": .init(stop: .init(kind: .cc, number: 70))])
            selected.tempo.bpm = 93
            selected.tracks[0].preset.program = 11
            try manager.save(selected)
            // The committed edit must update both template and exclusions before main delivery.
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [:])
            store.receiveMIDI(.noteOn(channel: 1, note: 60, velocity: 70), hostTime: 120, source: "A")
            #expect(!store.selectTemplate(id: original.id))
            store.stopRecording(hostTime: 130)
            await drainMainQueue()
            #expect(store.session.template == selected)
            let result = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(result.bpm == 93)
            #expect(controllerNumbers(result) == [64])
            guard case .programChange(channel: 0, program: 11) = try #require(result.tickEvents.first).event else {
                Issue.record("Expected the edited template's program")
                return
            }
        }
    }

    @Test @MainActor func switchingToImmediateWhileWaitingStartsAtTheSwitchAndKeepsControllers() async throws {
        try await withStore(mode: .dialog) { store, manager, _, _ in
            let immediate = manager.getDefault()
            var armed = Template.makeDefault()
            armed.recordingStartMode = .firstNote
            try manager.save(armed)
            #expect(store.selectTemplate(id: armed.id))
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.controlChange(channel: 1, controller: 64, value: 127), hostTime: 110, source: "A")
            await drainMainQueue()
            let id = try #require(store.activeRecordingID)

            let before = mach_absolute_time()
            #expect(store.selectTemplate(id: immediate.id))
            let after = mach_absolute_time()
            await drainMainQueue()
            #expect(store.session.state == .recording)
            #expect(store.session.startedAt != nil)
            #expect(store.activeRecordingID == id)

            let noteTime = after + hostTicks(forNanoseconds: 500_000_000)
            store.receiveMIDI(.noteOn(channel: 1, note: 60, velocity: 100), hostTime: noteTime, source: "A")
            store.stopRecording(hostTime: noteTime + hostTicks(forNanoseconds: 100_000_000))
            await drainMainQueue()
            let item = try #require(store.items.first)
            guard case .unsaved(let tracks, let origin) = item.state else {
                Issue.record("Expected the immediate recording")
                return
            }
            #expect((before...after).contains(origin))
            let result = try parse(try #require(tracks["A"]), start: origin)
            #expect(controllerNumbers(result) == [64])
            #expect(result.tickEvents.dropFirst().first?.absoluteTick == 0)
            #expect((result.tickEvents.dropFirst(2).first?.absoluteTick ?? 0) > 0)
        }
    }

    @Test func immediateTemplateSwitchTimestampsAfterAcquiringInputLock() throws {
        var template = Template.makeDefault()
        template.recordingStartMode = .firstNote
        template.metronomeEnabled = true
        let preset = SoundFontPresetResolver.dls(for: template.tracks[0].preset)
        let input = RecordingMIDIInput(template: template, resolvedPreset: preset, now: { Date() })
        input.control(.start(Date()), hostTime: 100) { _ in }

        let inCallback = DispatchSemaphore(value: 0)
        let switchReady = DispatchSemaphore(value: 0)
        let callbackTime = OSAllocatedUnfairLock(initialState: UInt64(0))
        DispatchQueue.global().async {
            input.receive(.controlChange(channel: 0, controller: 64, value: 127), hostTime: 101,
                          source: "Test", play: { _ in
                inCallback.signal()
                guard switchReady.wait(timeout: .now() + .seconds(2)) == .success else { return }
                // Hold the input lock briefly as the template switch attempts to acquire it.
                let delay = DispatchSemaphore(value: 0)
                _ = delay.wait(timeout: .now() + .milliseconds(100))
                callbackTime.withLock { $0 = mach_absolute_time() }
            }, publish: { _ in })
        }
        try #require(inCallback.wait(timeout: .now() + .seconds(2)) == .success)

        template.recordingStartMode = .immediate
        template.tracks[0].preset.program = 9
        let selected = SoundFontPresetResolver.dls(for: template.tracks[0].preset)
        var started: RecordingMIDIInput.Start?
        switchReady.signal()
        let change = input.updateTemplate(template, loading: selected, onlyWhenNotRecording: true) { result in
            if case .started(let start) = result { started = start }
        }
        let start = try #require(started)
        let insideCallback = callbackTime.withLock { $0 }
        #expect(insideCallback > 0)
        #expect(start.hostTime >= insideCallback)
        #expect(start.metronome?.origin == start.hostTime)
        #expect(start.resolvedPreset == selected)
        guard case .load(let update) = change else {
            Issue.record("Expected the preset to be installed before loading")
            return
        }
        input.finishPresetUpdate(update, with: .loaded(selected))
    }

    @Test @MainActor func waitingCancellationDiscardsCCAndCannotCancelTheNextSession() async throws {
        try await withStore(mode: .dialog) { store, manager, directory, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [
                "A": .init(stop: .init(kind: .cc, number: 20))
            ])

            store.performRecordingAction(displayedSessionID: nil)
            store.receiveMIDI(.controlChange(channel: 0, controller: 64, value: 127), hostTime: 0, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            let cancelled = try #require(store.activeRecordingID)
            store.performRecordingAction(displayedSessionID: cancelled)
            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(store.activeRecordingID == nil)
            #expect(!store.showBPMSheet)
            #expect(store.items.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: directory.path))

            store.performRecordingAction(displayedSessionID: nil)
            await drainMainQueue()
            let nextID = try #require(store.activeRecordingID)
            #expect(nextID != cancelled)
            store.performRecordingAction(displayedSessionID: cancelled)
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            #expect(store.activeRecordingID == nextID)
            store.receiveMIDI(.controlChange(channel: 0, controller: 1, value: 80), hostTime: 0, source: "A")
            store.receiveMIDI(.controlChange(channel: 0, controller: 20, value: 127), hostTime: 0, source: "A")
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: 0, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(store.activeRecordingID == nil)
            #expect(!store.showBPMSheet)
            #expect(store.items.isEmpty)

            store.performRecordingAction(displayedSessionID: nil)
            store.receiveMIDI(.noteOn(channel: 0, note: 61, velocity: 100), hostTime: 0, source: "A")
            store.stopRecording()
            await drainMainQueue()
            let item = try #require(store.items.first)
            guard case .unsaved(let tracks, let origin) = item.state else {
                Issue.record("Expected a take from the subsequent session")
                return
            }
            #expect(controllerNumbers(try parse(try #require(tracks["A"]), start: origin)).isEmpty)
        }
    }

    @Test @MainActor func terminationDiscardsArmedSessionAndItsQueuedResults() async throws {
        try await withStore(mode: .auto) { store, manager, directory, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            try manager.save(template)
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.controlChange(channel: 0, controller: 64, value: 127), hostTime: 110, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            template.tempo.bpm = 90
            try manager.save(template)
            store.prepareForTermination()
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: 120, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(store.activeRecordingID == nil)
            #expect(!store.showBPMSheet)
            #expect(store.items.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }
    }

    @Test @MainActor func automaticSaveUsesSnapshotTempoAndCreatesOnlyPlayableDeviceFiles() async throws {
        try await withStore(mode: .auto) { store, manager, directory, _ in
            var template = manager.getDefault()
            template.tempo = Tempo(bpm: 96, isFreeTempo: true)
            let capturedMeter = TimeSignature(numerator: 7, denominator: 8)
            template.timeSignature = capturedMeter
            template.recordingStartMode = .immediate
            template.tracks[0].preset.program = 35
            try manager.save(template)
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            store.startRecording(hostTime: 100, startedAt: date)
            await drainMainQueue()
            #expect(store.session.state == .recording)
            #expect(store.session.startedAt == date)
            #expect(store.session.template == template)

            template.tempo.bpm = 140
            template.timeSignature = MIDIFileWriter.commonTime
            template.tracks[0].preset.program = 55
            try manager.save(template)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 100), hostTime: 120, source: "Keyboard")
            store.receiveMIDI(.noteOn(channel: 9, note: 62, velocity: 100), hostTime: 150, source: "IAC")
            store.receiveMIDI(.controlChange(channel: 2, controller: 64, value: 127), hostTime: 160, source: "CCOnly")
            store.stopRecording(hostTime: 200)

            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(store.session.effectiveTempo == 140)
            #expect(!store.showBPMSheet)
            let item = try #require(store.items.first)
            #expect(item.savedBPM == 96)
            #expect(item.savedURLs.count == 2)
            let filenames = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(Set(filenames) == Set(["\(item.displayName)_Keyboard.mid", "\(item.displayName)_IAC.mid"]))
            for url in item.savedURLs {
                let result = try MIDIFileReader.parse(url: url)
                #expect(result.bpm == 96)
                #expect(result.timeSignature == capturedMeter)
                #expect(result.instrumentName == InstrumentList.all.first(where: { $0.id == 35 })?.name)
                #expect(result.trackName == result.instrumentName)
                let restored = try #require(SoundFontMIDIMetadata.decode(result.soundFontTag))
                #expect(restored.fontId == "builtin:dls")
                #expect(restored.program == 35)
                let first = try #require(result.tickEvents.first)
                guard case .programChange(channel: 0, program: 35) = first.event else {
                    Issue.record("Expected the captured template program")
                    continue
                }
                #expect(first.absoluteTick == 0)
            }
        }
    }

    @Test @MainActor func dialogRetryUsesOriginalTempoAndDeletedCurrentTemplateFallsBack() async throws {
        try await withStore(mode: .dialog) { store, manager, _, _ in
            var original = manager.getDefault()
            original.tempo.bpm = 96
            original.timeSignature = TimeSignature(numerator: 3, denominator: 4)
            try manager.save(original)
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 120, source: "A")
            store.stopRecording(hostTime: 130)
            await drainMainQueue()
            let item = try #require(store.items.first)
            #expect(store.showBPMSheet)
            #expect(store.defaultBPM == 96)
            #expect(store.defaultTimeSignature == original.timeSignature)
            store.cancelSave()

            var replacement = Template.makeDefault()
            replacement.tempo.bpm = 135
            try manager.save(replacement)
            try manager.setDefault(replacement.id)
            #expect(store.currentTemplateID == original.id)
            try manager.delete(original.id)
            store.startRecording(hostTime: 200)
            await drainMainQueue()
            #expect(store.currentTemplateID == replacement.id)
            #expect(store.session.effectiveTempo == 135)
            store.stopRecording(hostTime: 250)

            store.retrySave(itemID: item.id)
            #expect(store.defaultBPM == 96)
            #expect(store.defaultTimeSignature == original.timeSignature)
            let enteredMeter = TimeSignature(numerator: 6, denominator: 8)
            store.savePending(bpm: store.defaultBPM, timeSignature: enteredMeter)
            let url = try #require(store.items.first?.savedURLs.first)
            let parsed = try MIDIFileReader.parse(url: url)
            #expect(parsed.bpm == 96)
            #expect(parsed.timeSignature == enteredMeter)
        }
    }

    @Test @MainActor func uiStopCutsTheFileAtItsHostTime() async throws {
        try await withStore(mode: .auto) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                         triggers: ["A": .init(start: .init(kind: .cc, number: 20))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 110, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 199, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 61, velocity: 80), hostTime: 201, source: "A")
            store.stopRecording(hostTime: 200)
            await drainMainQueue()

            let url = try #require(store.items.first?.savedURLs.first)
            #expect(noteNumbers(try MIDIFileReader.parse(url: url)) == [60, 60])
        }
    }

    @Test @MainActor func midiStopClosesOnlyItsSession() async throws {
        try await withStore(mode: .auto) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                         triggers: ["A": .init(stop: .init(kind: .cc, number: 21))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 198, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 200, source: "A")
            // A callback delivered after the stop cannot reopen the detached buffer.
            store.receiveMIDI(.noteOn(channel: 2, note: 62, velocity: 80), hostTime: 199, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 61, velocity: 80), hostTime: 201, source: "A")
            store.stopRecording(hostTime: 210)
            store.startRecording(hostTime: 300)
            await drainMainQueue()
            let nextID = try #require(store.activeRecordingID)
            #expect(store.isRecording)

            // A delayed transport event stamped in the previous session is stale too.
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 205, source: "A")
            await drainMainQueue()
            #expect(store.activeRecordingID == nextID)
            #expect(store.items.count == 1)
            let url = try #require(store.items.first?.savedURLs.first)
            #expect(noteNumbers(try MIDIFileReader.parse(url: url)) == [60, 60])
        }
    }

    @Test @MainActor func midiStopKeepsNotesAcceptedAtThePacketTimestamp() async throws {
        try await withStore(mode: .auto) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                         triggers: ["A": .init(stop: .init(kind: .cc, number: 21))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 61, velocity: 80), hostTime: 201, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 200, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 200, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 62, velocity: 80), hostTime: 200, source: "A")
            await drainMainQueue()

            let url = try #require(store.items.first?.savedURLs.first)
            #expect(noteNumbers(try MIDIFileReader.parse(url: url)) == [60, 60])
        }
    }

    @Test @MainActor func terminationSavesEveryQueuedAutomaticTakeAndDiscardsActiveCapture() async throws {
        try await withStore(mode: .auto) { store, manager, directory, _ in
            var template = manager.getDefault()
            template.tempo.bpm = 96
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [
                "A": .init(start: .init(kind: .cc, number: 20), stop: .init(kind: .cc, number: 21))
            ])
            for (time, note) in [(UInt64(100), UInt8(60)), (200, 62)] {
                store.startRecording(hostTime: time)
                store.receiveMIDI(.noteOn(channel: 2, note: note, velocity: 80), hostTime: time + 10, source: "A")
                store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: time + 20, source: "A")
            }
            store.startRecording(hostTime: 300)
            store.receiveMIDI(.noteOn(channel: 2, note: 64, velocity: 80), hostTime: 310, source: "A")
            #expect(store.items.isEmpty)

            store.prepareForTermination()

            #expect(!store.isRecording)
            #expect(store.items.count == 2)
            let filenames = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(filenames.count == 2)
            for (item, note) in zip(store.items, [UInt8(62), 60]) {
                let url = try #require(item.savedURLs.first)
                let parsed = try MIDIFileReader.parse(url: url)
                #expect(parsed.bpm == 96)
                #expect(noteNumbers(parsed) == [note, note])
            }

            await drainMainQueue()
            #expect(store.items.count == 2)
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) == Set(filenames))
        }
    }

    @Test @MainActor func terminationDiscardsQueuedAndDisplayedDialogTakes() async throws {
        try await withStore(mode: .dialog) { store, _, directory, _ in
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 110, source: "A")
            store.stopRecording(hostTime: 120)
            await drainMainQueue()
            #expect(store.pendingSaveItemID != nil)
            #expect(store.showBPMSheet)

            store.startRecording(hostTime: 200)
            store.receiveMIDI(.noteOn(channel: 2, note: 62, velocity: 80), hostTime: 210, source: "A")
            store.stopRecording(hostTime: 220)
            store.prepareForTermination()
            await drainMainQueue()

            #expect(store.items.isEmpty)
            #expect(store.pendingSaveItemID == nil)
            #expect(!store.showBPMSheet)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }
    }

    @Test @MainActor func staleDisplayedStopDoesNotStartOrStopAnotherSession() async throws {
        try await withStore(mode: .dialog) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [
                "A": .init(start: .init(kind: .cc, number: 20), stop: .init(kind: .cc, number: 21))
            ])
            store.startRecording(hostTime: 100)
            await drainMainQueue()
            let displayedID = try #require(store.activeRecordingID)
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 120, source: "A")
            #expect(store.isRecording)
            #expect(store.activeRecordingID == displayedID)

            store.performRecordingAction(displayedSessionID: displayedID)
            await drainMainQueue()
            #expect(!store.isRecording)
            #expect(store.activeRecordingID == nil)

            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 200, source: "A")
            store.performRecordingAction(displayedSessionID: displayedID)
            await drainMainQueue()
            let nextID = try #require(store.activeRecordingID)
            #expect(nextID != displayedID)
            #expect(store.isRecording)
            store.performRecordingAction(displayedSessionID: nextID)
            await drainMainQueue()
            #expect(!store.isRecording)
        }
    }

    @Test @MainActor func lateNoteIsDroppedAcrossMIDIRestart() async throws {
        try await withStore(mode: .dialog) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                         triggers: ["A": .init(start: .init(kind: .cc, number: 20), stop: .init(kind: .cc, number: 21))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 198, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 200, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 300, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 63, velocity: 80), hostTime: 199, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 61, velocity: 80), hostTime: 201, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 62, velocity: 80), hostTime: 301, source: "A")
            store.stopRecording(hostTime: 400)
            await drainMainQueue()

            #expect(store.items.count == 2)
            for (start, note) in [(UInt64(100), UInt8(60)), (300, 62)] {
                let item = try #require(store.items.first { item in
                    guard case .unsaved(_, let startHostTime) = item.state else { return false }
                    return startHostTime == start
                })
                guard case .unsaved(let tracks, _) = item.state else { return }
                let events = try #require(tracks["A"])
                #expect(noteNumbers(try parse(events, start: start)) == [note, note])
            }
        }
    }

    @Test @MainActor func triggerChangeExcludesBothMappingsForTheRecordedSource() async throws {
        try await withStore(mode: .auto) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                         triggers: ["A": .init(stop: .init(kind: .cc, number: 20))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 110, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 61, velocity: 80), hostTime: 110, source: "B")
            // Apply the mapping snapshot published when MIDI Learn completes.
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                         triggers: ["A": .init(stop: .init(kind: .cc, number: 21))])
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 120, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 0), hostTime: 130, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 0), hostTime: 130, source: "B")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 140, source: "A")
            await drainMainQueue()
            #expect(!store.isRecording)
            let urls = try #require(store.items.first?.savedURLs)
            let a = try #require(urls.first { $0.lastPathComponent.hasSuffix("_A.mid") })
            let b = try #require(urls.first { $0.lastPathComponent.hasSuffix("_B.mid") })
            #expect(controllerNumbers(try MIDIFileReader.parse(url: a)).isEmpty)
            #expect(controllerNumbers(try MIDIFileReader.parse(url: b)) == [21])
        }
    }

    @Test func closesRepeatedNotesInPlaybackOrderAndDropsUnmatchedOff() throws {
        let track = Template.makeDefault().tracks[0]
        let beat = hostTicks(forNanoseconds: 500_000_000)
        let start: UInt64 = 100
        var capture = RecordingCapture(startHostTime: start, track: track)
        capture.append(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: start + 2 * beat, source: "A")
        capture.append(.noteOff(channel: 2, note: 60), hostTime: start + beat, source: "A")
        capture.append(.noteOn(channel: 9, note: 60, velocity: 81), hostTime: start + 2 * beat, source: "A")

        let end = start + 3 * beat
        let events = try #require(capture.finishedTracks(stopHostTime: end)["A"])
        #expect(events.suffix(2).allSatisfy { $0.hostTime == end })
        let result = try parse(events, start: start)
        let statuses = result.tickEvents.compactMap { timed -> UInt8? in
            switch timed.event {
            case .noteOn(_, _, let velocity): velocity
            case .noteOff: 0
            default: nil
            }
        }
        #expect(statuses == [80, 81, 0, 0])
    }

    @Test(arguments: [false, true])
    @MainActor func completedDialogTakeRequestsStudioOnce(midiStop: Bool) async throws {
        try await withStore(mode: .dialog) { store, _, _, _ in
            var requests: [UUID] = []
            store.onStudioPresentationRequested = { [weak store] in
                guard let store, let id = store.pendingSaveItemID, store.showBPMSheet else {
                    Issue.record("Expected the BPM sheet to be pending before requesting the studio")
                    return
                }
                requests.append(id)
            }
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                                    triggers: ["A": .init(stop: .init(kind: .cc, number: 21))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: 110, source: "A")
            await drainMainQueue()
            #expect(requests.isEmpty)
            if midiStop {
                store.receiveMIDI(.controlChange(channel: 0, controller: 21, value: 127), hostTime: 120, source: "A")
            } else {
                let sessionID = try #require(store.activeRecordingID)
                store.performRecordingAction(displayedSessionID: sessionID)
            }
            await drainMainQueue()
            let item = try #require(store.items.first)
            #expect(store.pendingSaveItemID == item.id)
            #expect(requests == [item.id])
        }
    }

    @Test @MainActor func automaticallySavedTakeDoesNotRequestStudio() async throws {
        try await withStore(mode: .auto) { store, _, _, _ in
            var requestCount = 0
            store.onStudioPresentationRequested = { requestCount += 1 }
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: 110, source: "A")
            store.stopRecording(hostTime: 120)
            await drainMainQueue()
            #expect(store.items.first?.isSaved == true)
            #expect(!store.showBPMSheet)
            #expect(requestCount == 0)
        }
    }

    @Test(arguments: [false, true])
    @MainActor func stoppingWithoutNotesDoesNotRequestStudio(firstNoteMode: Bool) async throws {
        try await withStore(mode: .dialog) { store, manager, directory, _ in
            var requestCount = 0
            store.onStudioPresentationRequested = { requestCount += 1 }
            var template = manager.getDefault()
            template.recordingStartMode = firstNoteMode ? .firstNote : .immediate
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                                    triggers: ["A": .init(stop: .init(kind: .cc, number: 21))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.controlChange(channel: 0, controller: 64, value: 127), hostTime: 110, source: "A")
            await drainMainQueue()
            #expect(store.session.state == (firstNoteMode ? .waitingForFirstNote : .recording))
            store.receiveMIDI(.controlChange(channel: 0, controller: 21, value: 127), hostTime: 120, source: "A")
            await drainMainQueue()
            #expect(store.items.isEmpty)
            #expect(!store.showBPMSheet)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            #expect(requestCount == 0)
        }
    }

    @Test @MainActor func midiStopLeavesOpenBPMSheetBoundToItsOriginalItem() async throws {
        try await withStore(mode: .dialog) { store, manager, _, _ in
            var requestCount = 0
            store.onStudioPresentationRequested = { requestCount += 1 }
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                         triggers: ["A": .init(stop: .init(kind: .cc, number: 21))])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 110, source: "A")
            store.stopRecording(hostTime: 120)
            await drainMainQueue()
            let firstID = try #require(store.pendingSaveItemID)
            let firstBPM = store.defaultBPM
            #expect(requestCount == 1)

            var template = manager.getDefault()
            template.tempo.bpm = 97
            try manager.save(template)
            store.startRecording(hostTime: 200)
            store.receiveMIDI(.noteOn(channel: 2, note: 62, velocity: 80), hostTime: 210, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 220, source: "A")
            await drainMainQueue()

            #expect(store.items.count == 2)
            #expect(store.showBPMSheet)
            #expect(store.pendingSaveItemID == firstID)
            #expect(store.defaultBPM == firstBPM)
            #expect(requestCount == 1)
            store.savePending(bpm: 111)
            let first = try #require(store.items.first { $0.id == firstID })
            let url = try #require(first.savedURLs.first)
            let parsed = try MIDIFileReader.parse(url: url)
            #expect(parsed.bpm == 111)
            #expect(noteNumbers(parsed) == [60, 60])
            let second = try #require(store.items.first { $0.id != firstID })
            #expect(!second.isSaved)
            store.retrySave(itemID: second.id)
            #expect(store.pendingSaveItemID == second.id)
            #expect(store.defaultBPM == 97)
        }
    }

    @Test @MainActor func uiStopThenMIDIStartCapturesTheNewNoteBeforeMainQueueDelivery() async throws {
        try await withStore(mode: .auto) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [
                "A": .init(start: .init(kind: .cc, number: 20), stop: .init(kind: .cc, number: 21))
            ])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 190, source: "A")

            store.stopRecording(hostTime: 200)
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 195, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 61, velocity: 80), hostTime: 205, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 210, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 220, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 62, velocity: 80), hostTime: 230, source: "A")
            store.stopRecording(hostTime: 240)
            await drainMainQueue()

            #expect(!store.isRecording)
            #expect(store.items.count == 2)
            let old = try #require(store.items.last?.savedURLs.first)
            let new = try #require(store.items.first?.savedURLs.first)
            #expect(noteNumbers(try MIDIFileReader.parse(url: old)) == [60, 60])
            #expect(noteNumbers(try MIDIFileReader.parse(url: new)) == [62, 62])
        }
    }

    @Test @MainActor func consecutiveMIDIStopsDetachIndependentBuffers() async throws {
        try await withStore(mode: .dialog) { store, _, _, _ in
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [
                "A": .init(start: .init(kind: .cc, number: 20), stop: .init(kind: .cc, number: 21))
            ])
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 100, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 110, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 120, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 200, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 62, velocity: 80), hostTime: 210, source: "A")
            // A UI stop stamped between these sessions cannot close or clip the new one.
            store.stopRecording(hostTime: 150)
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 220, source: "A")
            await drainMainQueue()

            #expect(store.items.count == 2)
            #expect(Set(store.items.map(\.id)).count == 2)
            #expect(store.pendingSaveItemID == store.items.last?.id)
            for (item, start, stop, note) in [
                (store.items.last, UInt64(100), UInt64(120), UInt8(60)),
                (store.items.first, 200, 220, 62)
            ] {
                guard case .unsaved(let tracks, let startTime) = try #require(item).state else {
                    Issue.record("Expected a detached unsaved recording")
                    continue
                }
                #expect(startTime == start)
                let events = try #require(tracks["A"])
                #expect(events.last?.hostTime == stop)
                #expect(noteNumbers(try parse(events, start: start)) == [note, note])
            }
        }
    }

    @Test @MainActor func sameSecondAutomaticSavesKeepEachDevicesBytes() async throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try await withStore(mode: .auto, now: { date }) { store, _, directory, _ in
            for (start, note) in [(UInt64(100), UInt8(60)), (200, 62)] {
                store.startRecording(hostTime: start)
                store.receiveMIDI(.noteOn(channel: 2, note: note, velocity: 80), hostTime: start + 10, source: "A")
                store.receiveMIDI(.noteOn(channel: 2, note: note + 5, velocity: 80), hostTime: start + 20, source: "B")
                store.stopRecording(hostTime: start + 30)
            }
            await drainMainQueue()

            #expect(store.items.count == 2)
            let first = try #require(store.items.last)
            let second = try #require(store.items.first)
            #expect(first.date == second.date)
            #expect(first.displayName == second.displayName)
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(Set(files) == Set(["A", "B"].flatMap {
                ["\(first.displayName)_\($0).mid", "\(first.displayName)_\($0)_2.mid"]
            }))
            for (source, note) in [("A", UInt8(60)), ("B", 65)] {
                let old = try #require(first.savedURLs.first { $0.lastPathComponent.hasSuffix("_\(source).mid") })
                let new = try #require(second.savedURLs.first { $0.lastPathComponent.hasSuffix("_\(source)_2.mid") })
                #expect(try Data(contentsOf: old) != Data(contentsOf: new))
                #expect(noteNumbers(try MIDIFileReader.parse(url: old)) == [note, note])
                #expect(noteNumbers(try MIDIFileReader.parse(url: new)) == [note + 2, note + 2])
            }
        }
    }

    @Test @MainActor func portsWithTheSameLastWordRecordSeparatelyAndDisableIndependently() async throws {
        let a = "Dev A Port"
        let b = "Dev B Port"
        let sources = CurrentValueSubject<[MIDIInputSource], Never>([.init(id: 1, displayName: a),
                                                                     .init(id: 2, displayName: b)])
        try await withStore(mode: .dialog, midiSources: sources.eraseToAnyPublisher()) { store, _, _, settings in
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let noteA = MIDIEvent.noteOn(channel: 0, note: 60, velocity: 80)
            let noteB = MIDIEvent.noteOn(channel: 0, note: 65, velocity: 80)
            store.startRecording(hostTime: 100, startedAt: date)
            store.receiveMIDI(noteA, hostTime: 110, source: a)
            store.receiveMIDI(noteB, hostTime: 120, source: b)
            store.stopRecording(hostTime: 130)
            await drainMainQueue()

            let multi = try #require(store.items.first)
            guard case .unsaved(let tracks, _) = multi.state else {
                Issue.record("Expected an unsaved recording")
                return
            }
            #expect(Set(tracks.keys) == [a, b])
            store.savePending(bpm: 120)
            let files = try #require(store.items.first).savedURLs
            #expect(files.count == 2)
            for (source, note) in [(a, UInt8(60)), (b, 65)] {
                let file = try #require(files.first { $0.lastPathComponent == "\(multi.displayName)_\(source).mid" })
                #expect(noteNumbers(try MIDIFileReader.parse(url: file)) == [note, note])
            }

            settings.setSourceEnabled(false, for: a)
            #expect(settings.isSourceEnabled(b))
            store.startRecording(hostTime: 200, startedAt: date)
            store.receiveMIDI(noteA, hostTime: 210, source: a) { _ in
                Issue.record("A disabled port reached live playback")
            }
            store.receiveMIDI(noteB, hostTime: 220, source: b)
            store.stopRecording(hostTime: 230)
            await drainMainQueue()
            store.savePending(bpm: 120)
            let single = try #require(store.items.first)
            let file = try #require(single.savedURLs.first)
            #expect(single.savedURLs.count == 1)
            #expect(file.lastPathComponent == "\(single.displayName).mid")
            #expect(noteNumbers(try MIDIFileReader.parse(url: file)) == [65, 65])
        }
    }

    @Test @MainActor func legacyPortSettingsResolveBeforeInputAndOverridesPersistIndependently() async throws {
        let a = "Dev A Port"
        let b = "Dev B Port"
        let sources = CurrentValueSubject<[MIDIInputSource], Never>([.init(id: 1, displayName: a)])
        let legacy = SettingsStore.DeviceTriggers(
            start: .init(kind: .cc, number: 20), stop: .init(kind: .cc, number: 21), bpmKnobCC: 24
        )
        let disabledData = try JSONEncoder().encode(["Port"])
        let triggersData = try JSONEncoder().encode(["Port": legacy])
        try await withStore(mode: .auto, midiSources: sources.eraseToAnyPublisher(), configureDefaults: {
            $0.set(disabledData, forKey: "settings.disabledSources")
            $0.set(triggersData, forKey: "settings.deviceTriggers")
        }) { store, _, _, settings in
            sources.send([.init(id: 1, displayName: a), .init(id: 2, displayName: b)])
            let start = MIDIEvent.controlChange(channel: 0, controller: 20, value: 127)
            let stop = MIDIEvent.controlChange(channel: 0, controller: 21, value: 127)
            let knob = MIDIEvent.controlChange(channel: 0, controller: 24, value: 3)
            for source in [a, b] {
                #expect(!settings.isSourceEnabled(source))
                #expect(settings.triggers(for: source) == legacy)
                store.receiveMIDI(start, hostTime: 100, source: source) { _ in
                    Issue.record("A port disabled by the legacy key reached live playback")
                }
            }
            await drainMainQueue()
            #expect(store.session.state == .idle)

            settings.setSourceEnabled(true, for: a)
            store.receiveMIDI(knob, hostTime: 110, source: b)
            store.receiveMIDI(knob, hostTime: 120, source: a)
            await drainMainQueue()
            #expect(store.session.effectiveTempo == 123)
            store.receiveMIDI(start, hostTime: 130, source: a)
            store.receiveMIDI(stop, hostTime: 140, source: b)
            await drainMainQueue()
            #expect(store.session.state == .recording)
            store.receiveMIDI(stop, hostTime: 150, source: a)
            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(store.items.isEmpty)

            settings.clearTrigger(source: a, role: .start)
            settings.clearTrigger(source: a, role: .stop)
            settings.clearTrigger(source: a, role: .bpmKnob)
            #expect(settings.triggers(for: a) == nil)
            #expect(settings.triggers(for: b) == legacy)
            store.receiveMIDI(start, hostTime: 160, source: a)
            await drainMainQueue()
            #expect(store.session.state == .idle)

            settings.startLearning(source: a, role: .bpmKnob)
            store.receiveMIDI(knob, hostTime: 170, source: b)
            await drainMainQueue()
            #expect(settings.isLearning(source: a, role: .bpmKnob))
            store.receiveMIDI(.controlChange(channel: 0, controller: 25, value: 0), hostTime: 180, source: a)
            await drainMainQueue()
            #expect(settings.learningTarget == nil)
            #expect(settings.triggers(for: a) == .init(bpmKnobCC: 25))
            #expect(settings.triggers(for: b) == legacy)
            #expect(!settings.isSourceEnabled(b))
        }
    }

    @Test @MainActor func reloadKeepsLegacyKeysAndAnExplicitlyClearedPortMapping() throws {
        let name = "net.ceinfactory.app.impromptu.port-tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = SettingsStore.DeviceTriggers(start: .init(kind: .note, number: 60))
        let disabledData = try JSONEncoder().encode(["Port"])
        let triggersData = try JSONEncoder().encode(["Port": legacy])
        defaults.set(disabledData, forKey: "settings.disabledSources")
        defaults.set(triggersData, forKey: "settings.deviceTriggers")
        let settings = SettingsStore(defaults: defaults)
        // A literal port named "Port" must not overwrite its siblings' legacy key.
        settings.setSourceEnabled(true, for: "Port")
        settings.setSourceEnabled(false, for: "Dev C MIDI")
        settings.clearTrigger(source: "Port", role: .start)
        settings.startLearning(source: "Dev A Port", role: .bpmKnob)
        settings.learnTrigger(.init(kind: .cc, number: 25), for: try #require(settings.learningTarget))
        let loaded = SettingsStore(defaults: defaults)
        #expect(loaded.isSourceEnabled("Port"))
        #expect(!loaded.isSourceEnabled("Dev B Port"))
        #expect(!loaded.isSourceEnabled("Dev C MIDI"))
        #expect(loaded.triggers(for: "Port") == nil)
        #expect(loaded.triggers(for: "Dev A Port") == .init(start: legacy.start, bpmKnobCC: 25))
        #expect(loaded.triggers(for: "Dev B Port") == legacy)
        #expect(defaults.data(forKey: "settings.disabledSources") == disabledData)
        #expect(defaults.data(forKey: "settings.deviceTriggers") == triggersData)
    }

    @Test @MainActor func unsafePortSuffixesStayInSaveDirectoryAndKeepBothFiles() async throws {
        try await withStore(mode: .auto) { store, _, directory, _ in
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 80), hostTime: 110, source: "Dev/A: Port")
            store.receiveMIDI(.noteOn(channel: 0, note: 65, velocity: 80), hostTime: 120, source: "Dev:A/ Port")
            store.stopRecording(hostTime: 130)
            await drainMainQueue()

            let item = try #require(store.items.first)
            #expect(Set(item.savedURLs.map(\.lastPathComponent)) == [
                "\(item.displayName)_Dev-A- Port.mid", "\(item.displayName)_Dev-A- Port_2.mid"
            ])
            for (url, note) in zip(item.savedURLs, [UInt8(60), 65]) {
                #expect(url.deletingLastPathComponent().path == directory.path)
                #expect(noteNumbers(try MIDIFileReader.parse(url: url)) == [note, note])
            }
        }
    }

    @Test func packetAndConcurrentRoutingSwapKeepBothStopDecisions() throws {
        var template = Template.makeDefault()
        template.recordingStartMode = .immediate
        let input = RecordingMIDIInput(template: template, resolvedPreset: nil, now: { Date() })
        let stop = SettingsStore.TriggerEvent(kind: .cc, number: 21)
        let old = RecordingMIDIInput.Routing(endpointNames: [1: "Old"], triggers: [
            "Old": .init(start: .init(kind: .cc, number: 20), stop: stop)
        ])
        let new = RecordingMIDIInput.Routing(endpointNames: [1: "New"], triggers: [
            "New": .init(start: .init(kind: .cc, number: 22), stop: stop)
        ])
        input.updateRouting(old)

        let insidePacket = DispatchSemaphore(value: 0)
        let resumePacket = DispatchSemaphore(value: 0)
        let packetDone = DispatchSemaphore(value: 0)
        let swapping = DispatchSemaphore(value: 0)
        let swapped = DispatchSemaphore(value: 0)
        let stopped = OSAllocatedUnfairLock(initialState: [UUID]())
        let publish: @Sendable (RecordingMIDIInput.Result) -> Void = { result in
            if case .stopped(let id, _) = result { stopped.withLock { $0.append(id) } }
        }
        DispatchQueue.global().async {
            input.receive(from: 1, events: { deliver in
                deliver(.controlChange(channel: 0, controller: 20, value: 127), 100)
                deliver(.noteOn(channel: 0, note: 60, velocity: 80), 110)
                insidePacket.signal()
                _ = resumePacket.wait(timeout: .now() + 5)
                deliver(.controlChange(channel: 0, controller: 21, value: 127), 120)
            }, play: { _ in }, publish: publish)
            packetDone.signal()
        }
        #expect(insidePacket.wait(timeout: .now() + 5) == .success)
        DispatchQueue.global().async {
            swapping.signal()
            input.updateRouting(new)
            swapped.signal()
        }
        #expect(swapping.wait(timeout: .now() + 5) == .success)
        let earlySwap = swapped.wait(timeout: .now() + .milliseconds(30))
        #expect(earlySwap == .timedOut)
        resumePacket.signal()
        #expect(packetDone.wait(timeout: .now() + 5) == .success)
        if earlySwap == .timedOut {
            #expect(swapped.wait(timeout: .now() + 5) == .success)
        }

        input.receive(from: 1, events: { deliver in
            deliver(.controlChange(channel: 0, controller: 22, value: 127), 200)
            deliver(.noteOn(channel: 0, note: 65, velocity: 80), 210)
            deliver(.controlChange(channel: 0, controller: 21, value: 127), 220)
        }, play: { _ in }, publish: publish)
        let ids = stopped.withLock { $0 }
        #expect(ids.count == 2)
        let oldTake = try #require(ids.first.flatMap { input.takeStoppedRecording(id: $0) })
        let newTake = try #require(ids.dropFirst().first.flatMap { input.takeStoppedRecording(id: $0) })
        #expect(Set(oldTake.capture.finishedTracks(stopHostTime: 120).keys) == ["Old"])
        #expect(Set(newTake.capture.finishedTracks(stopHostTime: 220).keys) == ["New"])
    }

    @Test(arguments: [RecordingStartMode.immediate, .firstNote])
    @MainActor func renamedEndpointKeepsTakeKeyThroughNoteOffAndStop(mode: RecordingStartMode) async throws {
        let old = "Device Before"
        let renamed = "Device After"
        let renamedAgain = "Device Final"
        let sources = CurrentValueSubject<[MIDIInputSource], Never>([.init(id: 1, displayName: old)])
        let mapping = SettingsStore.DeviceTriggers(stop: .init(kind: .cc, number: 21))
        let legacy = try JSONEncoder().encode(["Before": mapping])
        try await withStore(mode: .dialog, midiSources: sources.eraseToAnyPublisher(), configureDefaults: {
            $0.set(legacy, forKey: "settings.deviceTriggers")
        }) { store, manager, _, settings in
            var template = manager.getDefault()
            template.recordingStartMode = mode
            try manager.save(template)
            store.startRecording(hostTime: 100)
            if mode == .firstNote {
                store.receiveMIDI(from: 1, events: { $0(.controlChange(channel: 0, controller: 64, value: 127), 105) })
                sources.send([.init(id: 1, displayName: renamed)])
            }
            store.receiveMIDI(from: 1, events: { $0(.noteOn(channel: 0, note: 60, velocity: 80), 110) })
            sources.send([.init(id: 1, displayName: renamedAgain)])
            settings.setSourceEnabled(false, for: renamedAgain)
            store.receiveMIDI(from: 1, events: { deliver in
                deliver(.noteOn(channel: 0, note: 65, velocity: 80), 111)
                deliver(.noteOff(channel: 0, note: 65), 112)
            }, play: { _ in Issue.record("The disabled renamed port reached live playback") })
            settings.setSourceEnabled(true, for: renamedAgain)
            store.receiveMIDI(from: 1, events: { deliver in
                deliver(.noteOff(channel: 0, note: 60), 120)
                deliver(.controlChange(channel: 0, controller: 21, value: 127), 130)
            })
            await drainMainQueue()

            let item = try #require(store.items.first)
            guard case .unsaved(let tracks, _) = item.state else {
                Issue.record("Expected an unsaved recording")
                return
            }
            #expect(Set(tracks.keys) == [old])
            let events = try #require(tracks[old])
            let noteOffTimes = events.compactMap { event -> UInt64? in
                guard case .noteOff = event.event else { return nil }
                return event.hostTime
            }
            #expect(noteOffTimes == [120])
            store.savePending(bpm: 120)
            let urls = try #require(store.items.first).savedURLs
            #expect(urls.count == 1)
            let parsed = try MIDIFileReader.parse(url: try #require(urls.first))
            #expect(noteNumbers(parsed) == [60, 60])
            #expect(controllerNumbers(parsed) == (mode == .firstNote ? [64] : []))
        }
    }

    @Test(arguments: [RecordingStartMode.immediate, .firstNote], [false, true])
    @MainActor func eitherTakeNameCanDisableRenamedEndpoint(mode: RecordingStartMode, disablePinned: Bool) async throws {
        let pinned = "Device Before"
        let current = "Device After"
        let sources = CurrentValueSubject<[MIDIInputSource], Never>([.init(id: 1, displayName: pinned)])
        try await withStore(mode: .auto, midiSources: sources.eraseToAnyPublisher()) { store, manager, _, settings in
            var template = manager.getDefault()
            template.recordingStartMode = mode
            try manager.save(template)
            store.startRecording(hostTime: 100)
            sources.send([.init(id: 1, displayName: current)])
            settings.setSourceEnabled(false, for: disablePinned ? pinned : current)
            #expect(settings.isSourceEnabled(pinned) == !disablePinned)
            #expect(settings.isSourceEnabled(current) == disablePinned)
            store.receiveMIDI(from: 1, events: { deliver in
                deliver(.controlChange(channel: 0, controller: 64, value: 127), 111)
                deliver(.noteOn(channel: 0, note: 65, velocity: 80), 112)
            }, play: { _ in Issue.record("A disabled take source reached live playback") })
            await drainMainQueue()
            #expect(store.session.state == (mode == .firstNote ? .waitingForFirstNote : .recording))

            settings.setSourceEnabled(true, for: disablePinned ? pinned : current)
            store.receiveMIDI(from: 1, events: { $0(.noteOn(channel: 0, note: 60, velocity: 80), 120) })
            store.stopRecording(hostTime: 130)
            await drainMainQueue()
            let urls = try #require(store.items.first).savedURLs
            #expect(urls.count == 1)
            let parsed = try MIDIFileReader.parse(url: try #require(urls.first))
            #expect(noteNumbers(parsed) == [60, 60])
            #expect(controllerNumbers(parsed).isEmpty)
        }
    }

    @Test @MainActor func renamedEndpointUsesCurrentTransportAndKnobInSameTake() async throws {
        let pinned = "Device Before"
        let current = "Device After"
        let sources = CurrentValueSubject<[MIDIInputSource], Never>([.init(id: 1, displayName: pinned)])
        let currentMapping = SettingsStore.DeviceTriggers(
            start: .init(kind: .note, number: 40), stop: .init(kind: .cc, number: 21), bpmKnobCC: 24
        )
        let legacy = try JSONEncoder().encode(["Before": .init(bpmKnobCC: 21), "After": currentMapping])
        try await withStore(mode: .auto, midiSources: sources.eraseToAnyPublisher(), configureDefaults: {
            $0.set(legacy, forKey: "settings.deviceTriggers")
        }) { store, manager, _, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            template.metronomeEnabled = false
            try manager.save(template)
            store.startRecording(hostTime: 100)
            // This previously buffered CC becomes a knob after the rename.
            store.receiveMIDI(from: 1, events: { $0(.controlChange(channel: 0, controller: 24, value: 90), 105) })
            sources.send([.init(id: 1, displayName: current)])
            store.receiveMIDI(from: 1, events: { deliver in
                deliver(.noteOn(channel: 0, note: 40, velocity: 80), 110)
                deliver(.controlChange(channel: 0, controller: 24, value: 3), 115)
            })
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            #expect(store.session.effectiveTempo == template.tempo.bpm + 3)

            store.receiveMIDI(from: 1, events: { deliver in
                deliver(.noteOn(channel: 0, note: 60, velocity: 80), 120)
                deliver(.controlChange(channel: 0, controller: 24, value: 3), 125)
                deliver(.controlChange(channel: 0, controller: 21, value: 127), 130)
            })
            await drainMainQueue()
            #expect(store.session.state == .idle)
            let parsed = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(noteNumbers(parsed) == [60, 60])
            #expect(controllerNumbers(parsed).isEmpty)
        }
    }

    @Test @MainActor func boundedKoreanNamesAndEmptyFallbackKeepAllNumberedFiles() async throws {
        try await withStore(mode: .dialog) { _, _, directory, _ in
            let korean = String(repeating: "한글", count: 200)
            let sources = ["", "Port", korean + "A", korean + "B"]
            let notes: [UInt8] = [60, 61, 62, 63]
            let tracks = Dictionary(uniqueKeysWithValues: zip(sources, notes.map { note in
                [TimedMIDIEvent(event: .noteOn(channel: 0, note: note, velocity: 80), hostTime: 100),
                 TimedMIDIEvent(event: .noteOff(channel: 0, note: note), hostTime: 200)]
            }))
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let first = try MIDIFileWriter.save(tracks: tracks, startHostTime: 100, bpm: 120, date: date,
                                                directory: directory)
            let second = try MIDIFileWriter.save(tracks: tracks, startHostTime: 100, bpm: 120, date: date,
                                                 directory: directory)
            let names = (first + second).map(\.lastPathComponent)
            #expect(Set(names).count == 8)
            #expect(names.allSatisfy { $0.utf8.count <= 200 && $0.decomposedStringWithCanonicalMapping.utf8.count <= 200 })
            #expect(names.contains { $0.hasSuffix("_Port.mid") })
            for number in 2...4 {
                #expect(names.contains { $0.hasSuffix("_Port_\(number).mid") })
                #expect(names.contains { $0.contains("한글") && $0.hasSuffix("_\(number).mid") })
            }
            for urls in [first, second] {
                #expect(urls.count == notes.count)
                for (url, note) in zip(urls, notes) {
                    #expect(noteNumbers(try MIDIFileReader.parse(url: url)) == [note, note])
                }
            }
        }
    }

    @Test @MainActor func replacingLearnRoleIgnoresInputFromThePreviousRequest() async throws {
        try await withStore(mode: .dialog) { store, _, _, settings in
            settings.startLearning(source: "A", role: .start)
            store.receiveMIDI(.controlChange(channel: 2, controller: 20, value: 127), hostTime: 100, source: "A")
            settings.startLearning(source: "A", role: .stop)
            await drainMainQueue()

            #expect(settings.learningTarget?.role == .stop)
            #expect(settings.triggers(for: "A") == nil)
            store.receiveMIDI(.controlChange(channel: 2, controller: 21, value: 127), hostTime: 110, source: "A")
            await drainMainQueue()
            #expect(settings.learningTarget == nil)
            #expect(settings.triggers(for: "A")?.start == nil)
            #expect(settings.triggers(for: "A")?.stop == .init(kind: .cc, number: 21))
        }
    }

    @Test @MainActor func learningRowMatchesSourceAndRoleAcrossRequestIDs() async throws {
        try await withStore(mode: .dialog) { _, _, _, settings in
            #expect(!settings.isLearning(source: "A", role: .start))
            settings.startLearning(source: "A", role: .start)
            let first = try #require(settings.learningTarget)
            #expect(settings.isLearning(source: first.sourceName, role: first.role))

            settings.startLearning(source: "A", role: .start)
            let second = try #require(settings.learningTarget)
            #expect(first.id != second.id)
            #expect(settings.isLearning(source: first.sourceName, role: first.role))
            #expect(!settings.isLearning(source: "B", role: .start))
            #expect(!settings.isLearning(source: "A", role: .stop))

            settings.cancelLearning()
            #expect(!settings.isLearning(source: "A", role: .start))
        }
    }

    @Test(arguments: [false, true])
    @MainActor func mappedTransportTakesPriorityDuringLearn(learningKnob: Bool) async throws {
        try await withStore(mode: .auto) { store, _, _, settings in
            let start = MIDIEvent.controlChange(channel: 2, controller: 20, value: 127)
            let stop = MIDIEvent.controlChange(channel: 2, controller: 21, value: 127)
            let role: SettingsStore.LearningTarget.Role = learningKnob ? .bpmKnob : .stop
            settings.startLearning(source: "A", role: .start)
            settings.learnTrigger(.init(kind: .cc, number: 20), for: try #require(settings.learningTarget))
            settings.startLearning(source: "A", role: .stop)
            settings.learnTrigger(.init(kind: .cc, number: 21), for: try #require(settings.learningTarget))
            settings.startLearning(source: "A", role: role)
            let target = try #require(settings.learningTarget)

            // Stop goes through transport even while idle, without consuming the Learn request.
            store.receiveMIDI(stop, hostTime: 100, source: "A")
            await drainMainQueue()
            #expect(settings.learningTarget == target)

            store.receiveMIDI(start, hostTime: 110, source: "A")
            store.receiveMIDI(.controlChange(channel: 2, controller: 25, value: 127), hostTime: 111, source: "A")
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 90), hostTime: 120, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .recording)
            #expect(settings.learningTarget == nil)
            #expect(settings.triggers(for: "A") == .init(start: .init(kind: .cc, number: 20),
                                                        stop: .init(kind: .cc, number: 21)))

            store.receiveMIDI(stop, hostTime: 130, source: "A")
            await drainMainQueue()
            let parsed = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(noteNumbers(parsed) == [60, 60])
        }
    }

    @Test(arguments: [RecordingStartMode.immediate, .firstNote])
    @MainActor func cancelledIdleLearnDoesNotBecomeTransportAndSessionLearnDoesNotConsumeNotes(
        mode: RecordingStartMode
    ) async throws {
        try await withStore(mode: .dialog) { store, manager, _, settings in
            var template = manager.getDefault()
            template.recordingStartMode = mode
            try manager.save(template)
            let preview = TemplatePresetPreview(fonts: SoundFontManager()) { .loaded($0) }
            preview.attach(to: store)
            #expect(!SettingsView.isLearnDisabled(session: preview))

            let start = MIDIEvent.controlChange(channel: 2, controller: 20, value: 127)
            settings.startLearning(source: "A", role: .start)
            store.receiveMIDI(start, hostTime: 90, source: "A")
            await drainMainQueue()
            #expect(settings.triggers(for: "A")?.start == .init(kind: .cc, number: 20))

            settings.startLearning(source: "A", role: .stop)
            store.receiveMIDI(.controlChange(channel: 2, controller: 22, value: 127), hostTime: 100, source: "A")
            settings.cancelLearning()
            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(settings.triggers(for: "A")?.stop == nil)

            store.receiveMIDI(start, hostTime: 110, source: "A")
            await drainMainQueue()
            #expect(store.session.state == (mode == .firstNote ? .waitingForFirstNote : .recording))
            #expect(SettingsView.isLearnDisabled(session: preview))
            // Simulate a request that reached routing despite the disabled Learn button.
            settings.startLearning(source: "A", role: .stop)
            store.receiveMIDI(.noteOn(channel: 2, note: 59, velocity: 80), hostTime: 120, source: "A")
            await drainMainQueue()
            #expect(settings.isLearning(source: "A", role: .stop) == (mode == .immediate))
            #expect(store.session.state == .recording)
            #expect(SettingsView.isLearnDisabled(session: preview))
            settings.cancelLearning()
            store.receiveMIDI(.noteOn(channel: 2, note: 60, velocity: 80), hostTime: 130, source: "A")
            store.stopRecording(hostTime: 140)
            await drainMainQueue()
            #expect(!SettingsView.isLearnDisabled(session: preview))
            let item = try #require(store.items.first)
            guard case .unsaved(let tracks, let startTime) = item.state else {
                Issue.record("Expected an unsaved recording")
                return
            }
            #expect(settings.triggers(for: "A")?.stop == nil)
            #expect(noteNumbers(try parse(try #require(tracks["A"]), start: startTime)) == [59, 60, 59, 60])
        }
    }

    @Test(arguments: [
        (UInt8(1), 1), (7, 7), (63, 63), (64, 0), (65, -63), (126, -2), (127, -1), (0, 0)
    ])
    func decodesTwosComplementKnobDelta(value: UInt8, expected: Int) {
        #expect(RecordingMIDIInput.decodeDelta(value) == expected)
    }

    @Test func decodesLegacyDeviceTriggersWithoutAKnob() throws {
        let data = Data(#"{"A":{"start":{"kind":"note","number":60},"stop":{"kind":"cc","number":20}}}"#.utf8)
        let mappings = try JSONDecoder().decode([String: SettingsStore.DeviceTriggers].self, from: data)
        #expect(mappings["A"] == .init(start: .init(kind: .note, number: 60), stop: .init(kind: .cc, number: 20)))
        #expect(mappings["A"]?.bpmKnobCC == nil)
    }

    @Test @MainActor func persistsAndClearsKnobWithoutDiscardingTransport() throws {
        let name = "net.ceinfactory.app.impromptu.knob-tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        let settings = SettingsStore(defaults: defaults)
        let start = SettingsStore.TriggerEvent(kind: .cc, number: 20)
        settings.startLearning(source: "A", role: .start)
        settings.learnTrigger(start, for: try #require(settings.learningTarget))
        settings.startLearning(source: "A", role: .bpmKnob)
        settings.learnTrigger(.init(kind: .cc, number: 24), for: try #require(settings.learningTarget))
        let loaded = SettingsStore(defaults: defaults)
        #expect(loaded.triggers(for: "A") == .init(start: start, bpmKnobCC: 24))

        loaded.clearTrigger(source: "A", role: .bpmKnob)
        #expect(SettingsStore(defaults: defaults).triggers(for: "A") == .init(start: start))
    }

    @Test @MainActor func learnsOnlyCCForKnobWithRequestIdentityAndUpdatesRouting() async throws {
        try await withStore(mode: .dialog) { store, _, _, settings in
            settings.startLearning(source: "A", role: .bpmKnob)
            let old = try #require(settings.learningTarget)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 80), hostTime: 100, source: "A")
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 7), hostTime: 110, source: "B")
            await drainMainQueue()
            #expect(settings.learningTarget?.id == old.id)
            #expect(settings.triggers(for: "A") == nil)
            #expect(settings.triggers(for: "B") == nil)

            store.receiveMIDI(.controlChange(channel: 0, controller: 23, value: 7), hostTime: 120, source: "A")
            settings.startLearning(source: "A", role: .bpmKnob)
            await drainMainQueue()
            #expect(settings.isLearning(source: "A", role: .bpmKnob))
            #expect(settings.triggers(for: "A") == nil)
            #expect(settings.triggers(for: "B") == nil)

            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 0), hostTime: 130, source: "A")
            await drainMainQueue()
            #expect(settings.learningTarget == nil)
            #expect(settings.triggers(for: "A")?.bpmKnobCC == 24)

            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 7), hostTime: 140, source: "A")
            await drainMainQueue()
            #expect(store.session.effectiveTempo == 127)
            settings.clearTrigger(source: "A", role: .bpmKnob)
            #expect(settings.triggers(for: "A") == nil)
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 7), hostTime: 150, source: "A")
            await drainMainQueue()
            #expect(store.session.effectiveTempo == 127)
        }
    }

    @Test @MainActor func capturesNotesWhileKnobLearningAndAfterSettingsCancel() async throws {
        try await withStore(mode: .auto) { store, _, _, settings in
            store.startRecording(hostTime: 100)
            await drainMainQueue()
            settings.startLearning(source: "A", role: .bpmKnob)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: 110, source: "A")
            store.receiveMIDI(.noteOff(channel: 0, note: 60), hostTime: 120, source: "A")
            #expect(settings.isLearning(source: "A", role: .bpmKnob))
            // A knob Learn request injected during a session cannot consume the input or change its mapping.
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 1), hostTime: 130, source: "A")
            await drainMainQueue()
            #expect(settings.isLearning(source: "A", role: .bpmKnob))
            settings.cancelLearning()
            store.receiveMIDI(.noteOn(channel: 0, note: 62, velocity: 90), hostTime: 140, source: "A")
            store.stopRecording(hostTime: 150)
            await drainMainQueue()
            #expect(settings.learningTarget == nil)
            #expect(settings.triggers(for: "A") == nil)
            let parsed = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(noteNumbers(parsed) == [60, 60, 62, 62])
            #expect(controllerNumbers(parsed) == [24])
        }
    }

    @Test(arguments: [RecordingStartMode.immediate, .firstNote])
    @MainActor func startingTakeCancelsLearningBeforeFollowingPacket(mode: RecordingStartMode) async throws {
        try await withStore(mode: .auto) { store, manager, _, settings in
            var template = manager.getDefault()
            template.recordingStartMode = mode
            try manager.save(template)
            settings.startLearning(source: "A", role: .start)
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: 110, source: "A")
            store.stopRecording(hostTime: 120)
            await drainMainQueue()
            #expect(settings.learningTarget == nil)
            #expect(settings.triggers(for: "A") == nil)
            let parsed = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(noteNumbers(parsed) == [60, 60])
        }
    }

    @Test(arguments: [(238, UInt8(5), 240), (42, UInt8(123), 40)])
    @MainActor func clampsKnobTempoAndResetsOnSelectionAndEdit(base: Int, value: UInt8, expected: Int) async throws {
        try await withStore(mode: .dialog) { store, manager, _, _ in
            var initial = manager.getDefault()
            initial.tempo.bpm = base
            try manager.save(initial)
            var next = Template.makeDefault()
            next.name = "Alternate"
            next.tempo.bpm = 90
            try manager.save(next)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: ["A": .init(bpmKnobCC: 24)])
            let knob = MIDIEvent.controlChange(channel: 0, controller: 24, value: value)
            store.receiveMIDI(knob, hostTime: 100, source: "B")
            await drainMainQueue()
            #expect(store.session.effectiveTempo == base)
            store.receiveMIDI(knob, hostTime: 110, source: "A")
            await drainMainQueue()
            #expect(store.session.effectiveTempo == expected)

            #expect(store.selectTemplate(id: next.id))
            await drainMainQueue()
            #expect(store.session.effectiveTempo == 90)

            store.receiveMIDI(knob, hostTime: 120, source: "A")
            next.name = "Edited alternate"
            try manager.save(next)
            await drainMainQueue()
            #expect(store.session.effectiveTempo == 90)

            store.receiveMIDI(knob, hostTime: 130, source: "A")
            #expect(store.selectTemplate(id: next.id))
            await drainMainQueue()
            #expect(store.session.effectiveTempo == 90)
        }
    }

    @Test(arguments: [SettingsStore.SaveMode.dialog, .auto])
    @MainActor func savesFreeTempoCapturedAtStartAndResetsWhenStopped(mode: SettingsStore.SaveMode) async throws {
        try await withStore(mode: mode) { store, manager, _, _ in
            var template = manager.getDefault()
            template.tempo.isFreeTempo = true
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: ["A": .init(bpmKnobCC: 24)])
            let knob = MIDIEvent.controlChange(channel: 0, controller: 24, value: 7)
            store.receiveMIDI(knob, hostTime: 100, source: "A")
            store.startRecording(hostTime: 110)
            store.receiveMIDI(knob, hostTime: 120, source: "A")
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: 130, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .recording)
            #expect(store.session.effectiveTempo == 127)

            store.stopRecording(hostTime: 140)
            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(store.session.effectiveTempo == 120)
            if mode == .dialog {
                #expect(store.defaultBPM == 127)
                let id = try #require(store.pendingSaveItemID)
                store.cancelSave()
                #expect(store.session.effectiveTempo == 120)
                store.retrySave(itemID: id)
                #expect(store.defaultBPM == 127)
                store.savePending(bpm: store.defaultBPM)
            }
            let url = try #require(store.items.first?.savedURLs.first)
            let saved = try MIDIFileReader.parse(url: url)
            #expect(saved.bpm == 127)
            #expect(controllerNumbers(saved).isEmpty)
        }
    }

    @Test @MainActor func cancellingWaitingResetsKnobTempoAndDiscardsItsCapture() async throws {
        try await withStore(mode: .dialog) { store, manager, _, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: ["A": .init(bpmKnobCC: 24)])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 7), hostTime: 110, source: "A")
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            #expect(store.session.effectiveTempo == 127)

            store.stopRecording(hostTime: 120)
            store.startRecording(hostTime: 130)
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)
            #expect(store.session.effectiveTempo == 120)
            #expect(store.items.isEmpty)
        }
    }

    @Test(arguments: [
        (UInt64(1_300_000_000), 120, UInt32(1248)),
        (UInt64(1_500_000_000), 132, UInt32(0)),
        (UInt64(3_000_000_000), 132, UInt32(1584))
    ])
    @MainActor func waitingTempoRetimesClicksAndAlignsFirstNote(
        firstNoteNanos: UInt64, expectedTempo: Int, expectedTick: UInt32
    ) async throws {
        var grids: [MetronomeGrid?] = []
        try await withStore(mode: .auto, setMetronomeGrid: { grids.append($0) }) { store, manager, _, _ in
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            template.metronomeEnabled = true
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: ["A": .init(bpmKnobCC: 24)])
            let origin: UInt64 = 100
            store.startRecording(hostTime: origin)
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 5),
                              hostTime: origin + hostTicks(forNanoseconds: 1_200_000_000), source: "A")
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 7),
                              hostTime: origin + hostTicks(forNanoseconds: 1_250_000_000), source: "A")
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 32),
                              hostTime: origin + hostTicks(forNanoseconds: 1_250_000_000), source: "B")
            await drainMainQueue()

            #expect(store.session.state == .waitingForFirstNote)
            #expect(store.session.effectiveTempo == 132)
            #expect(grids.count == 3)
            let old = try #require(grids.first.flatMap { $0 })
            let retimed = try #require(grids.last.flatMap { $0 })
            #expect(old.beatInterval == 0.5)
            #expect(retimed.origin == old.hostTime(forBeat: 3))
            #expect(retimed.accent(forBeat: 0) == .downbeat)
            #expect(retimed.beatInterval == 60.0 / 132)
            let barLength = Double(retimed.hostTime(forBeat: 4) - retimed.origin) / MetronomeGrid.hostTicksPerSecond
            #expect(abs(barLength - 4 * 60.0 / 132) < 0.000_001)

            let note = origin + hostTicks(forNanoseconds: firstNoteNanos)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: note, source: "A")
            store.receiveMIDI(.noteOn(channel: 0, note: 65, velocity: 90), hostTime: note, source: "B")
            store.stopRecording(hostTime: note + hostTicks(forNanoseconds: 100_000_000))
            await drainMainQueue()
            #expect(grids.suffix(2) == [expectedTempo == 120 ? old : retimed, nil])

            let urls = try #require(store.items.first?.savedURLs)
            let a = try #require(urls.first { $0.lastPathComponent.hasSuffix("_A.mid") })
            let b = try #require(urls.first { $0.lastPathComponent.hasSuffix("_B.mid") })
            let take = try MIDIFileReader.parse(url: a)
            #expect(take.bpm == expectedTempo)
            #expect(take.ppqn == 480)
            #expect(take.tickEvents.dropFirst().first?.absoluteTick == expectedTick)
            #expect(controllerNumbers(take).isEmpty)
            #expect(controllerNumbers(try MIDIFileReader.parse(url: b)) == [24])
        }
    }

    @Test @MainActor func firstNoteStaysInFirstBarBeforeLargeTempoChangeTakesEffect() async throws {
        var grids: [MetronomeGrid?] = []
        try await withStore(mode: .auto, setMetronomeGrid: { grids.append($0) }) { store, manager, _, _ in
            var template = manager.getDefault()
            template.tempo.bpm = 40
            template.recordingStartMode = .firstNote
            template.metronomeEnabled = true
            try manager.save(template)
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: ["A": .init(bpmKnobCC: 24)])
            let origin: UInt64 = 100
            store.startRecording(hostTime: origin)
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 63),
                              hostTime: origin + hostTicks(forNanoseconds: 5_100_000_000), source: "A")
            await drainMainQueue()
            #expect(store.session.effectiveTempo == 103)
            #expect(grids.last.flatMap { $0 }?.origin == origin + hostTicks(forNanoseconds: 6_000_000_000))
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90),
                              hostTime: origin + hostTicks(forNanoseconds: 5_200_000_000), source: "A")
            store.stopRecording(hostTime: origin + hostTicks(forNanoseconds: 5_300_000_000))
            await drainMainQueue()

            let take = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(take.bpm == 40)
            #expect(take.ppqn == 480)
            #expect(take.tickEvents.dropFirst().first?.absoluteTick == 1664)
        }
    }

    @Test func restoringMetronomeGridKeepsPlayingClickAndReplacesFutureClicks() throws {
        var template = Template.makeDefault()
        template.tempo.bpm = 40
        template.metronomeEnabled = true
        let grid = try #require(MetronomeGrid(template: template, origin: 100))
        let click = grid.hostTime(forBeat: 3)
        let now = click + hostTicks(forNanoseconds: 15_000_000)
        let pending = grid.retimed(to: 103, at: click + hostTicks(forNanoseconds: 5_000_000))
        let future = pending.hostTime(forBeat: 1)
        var stopped: [Int] = []
        let scheduled: [(UInt64?, MetronomeGrid.Accent?)] = [
            (click, .ordinary), (pending.origin, .downbeat), (future, .ordinary), (nil, nil)
        ]
        let restored = Metronome.replaceClicks(restoring: grid, from: pending, scheduled: scheduled,
                                               now: { now }, cancel: { stopped.append($0) })
        #expect(restored)
        #expect(pending.origin == grid.hostTime(forBeat: 4))
        #expect(stopped == [2])

        // Main-queue delivery may arrive after a scheduled click's start.
        stopped.removeAll()
        let restoredLate = Metronome.replaceClicks(restoring: grid, from: pending, scheduled: scheduled,
                                                   now: { future }, cancel: { stopped.append($0) })
        #expect(restoredLate)
        #expect(stopped.isEmpty)
    }

    @Test(arguments: [
        (4, 4, 2, 24), (3, 4, 2, 24), (6, 8, 3, 12),
        (7, 8, 3, 12), (2, 2, 1, 48), (12, 16, 4, 6)
    ])
    func writesExactTimeSignatureAndReadsItBack(numerator: Int, denominator: Int, exponent: Int, clocks: Int) throws {
        let signature = TimeSignature(numerator: numerator, denominator: denominator)
        let data = MIDIFileWriter.buildSMF(events: [], startHostTime: 0, bpm: 120, timeSignature: signature)
        #expect(Array(data[29..<37]) == [0, 0xFF, 0x58, 4, UInt8(numerator), UInt8(exponent), UInt8(clocks), 8])
        #expect(try MIDIFileReader.parse(data: data).timeSignature == signature)
    }

    @Test func readsLegacyCommonTimeAndUsesOnlyTheFirstTimeSignature() throws {
        let end: [UInt8] = [0, 0xFF, 0x2F, 0]
        let legacy = smf(track: end)
        let parsedLegacy = try MIDIFileReader.parse(data: legacy)
        #expect(parsedLegacy.timeSignature == MIDIFileWriter.commonTime)

        let first: [UInt8] = [0, 0xFF, 0x58, 4, 3, 2, 24, 8]
        let later: [UInt8] = [0x8B, 0x20, 0xFF, 0x58, 4, 6, 3, 12, 8]
        let waltz = TimeSignature(numerator: 3, denominator: 4)
        #expect(try MIDIFileReader.parse(data: smf(track: first + later + end)).timeSignature == waltz)
        #expect(MIDIFileWriter.replacingTimeSignature(in: legacy, parsed: parsedLegacy, with: waltz)
                == smf(track: first + end))
    }

    @Test @MainActor func editsMeterWithoutChangingAnyOtherEventBytesThenEditsTempoAndMeter() async throws {
        try await withStore(mode: .dialog) { store, _, directory, _ in
            let tempo: [UInt8] = [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20]
            let oldMeter: [UInt8] = [0, 0xFF, 0x58, 4, 4, 2, 24, 8]
            let newMeter: [UInt8] = [0, 0xFF, 0x58, 4, 7, 3, 12, 8]
            let events: [UInt8] = [
                0, 0xFF, 0x03, 1, 65,       // track name
                0, 0xC0, 35,                // program
                0, 0xB0, 64, 127,           // pedal down
                0x81, 0x00, 0x90, 60, 100,  // note-on after a multi-byte delta
                1, 64, 90,                  // running status
                0x83, 0x60, 0x80, 60, 50,   // nonzero release velocity
                1, 64, 40,                  // running status
                0, 0xB0, 64, 0,
                0, 0xFF, 0x2F, 0
            ]
            let original = smf(track: tempo + oldMeter + events)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("Impromptu_261210_100000.mid")
            try original.write(to: url)
            store.scanDiskFiles()
            let item = try #require(store.items.first)
            let septuple = TimeSignature(numerator: 7, denominator: 8)
            store.editBPM(itemID: item.id, newBPM: 120, timeSignature: septuple)
            #expect(try Data(contentsOf: url) == smf(track: tempo + newMeter + events))
            #expect(store.items.first?.timeSignature == septuple)
            let before = try MIDIFileReader.parse(url: url)

            let cutTime = TimeSignature(numerator: 2, denominator: 2)
            store.editBPM(itemID: item.id, newBPM: 96, timeSignature: cutTime)
            let after = try MIDIFileReader.parse(url: url)
            #expect(after.timeSignature == cutTime)
            #expect(after.bpm == 96)
            #expect(after.ppqn == 480)
            #expect(after.trackName == before.trackName)
            #expect(after.tickEvents.map(\.absoluteTick) == before.tickEvents.map(\.absoluteTick))
        }
    }

    @Test @MainActor func editsTempoInPlaceAndKeepsExternalTempoOnMeterSubmit() async throws {
        try await withStore(mode: .dialog) { store, _, directory, _ in
            let originalTempo: [UInt8] = [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20]
            let editedTempo: [UInt8] = [0, 0xFF, 0x51, 3, 0x09, 0x89, 0x68]
            let originalMeter: [UInt8] = [0, 0xFF, 0x58, 4, 3, 2, 25, 9]
            let commonMeter: [UInt8] = [0, 0xFF, 0x58, 4, 4, 2, 25, 9]
            let waltz = TimeSignature(numerator: 3, denominator: 4)
            let maxDelta: [UInt8] = [0xFF, 0xFF, 0xFF, 0x7F]
            var events: [UInt8] = [0, 0xFF, 0x01, 4, 84, 101, 120, 116]  // Text
            events += [0, 0xFF, 0x01, 8] + Array("SF2:Test".utf8)
            events += [0, 0x90, 60, 96]
            events += maxDelta + [0xFF, 0x06, 1, 65]  // Marker
            events += maxDelta + [0x80, 60, 64]      // Note Off with release velocity
            events += [0, 0xFF, 0x2F, 0]
            let original = smf(track: originalTempo + originalMeter + events)
            let tempoEdited = smf(track: editedTempo + originalMeter + events)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("Impromptu_261210_100001.mid")
            try original.write(to: url)
            store.scanDiskFiles()
            let item = try #require(store.items.first)

            _ = try store.editBPM(itemID: item.id, newBPM: 96).get()
            #expect(try Data(contentsOf: url) == tempoEdited)

            // A sheet still shows 96 while a separate writer restores 120 on disk.
            try original.write(to: url, options: .atomic)
            let updated = try store.editBPM(itemID: item.id, newBPM: 96,
                                            timeSignature: MIDIFileWriter.commonTime,
                                            displayedBPM: 96, displayedTimeSignature: waltz).get()
            let meterEdited = try Data(contentsOf: url)
            #expect(meterEdited == smf(track: originalTempo + commonMeter + events))
            #expect(zip(original, meterEdited).filter { $0.0 != $0.1 }.count == 1)
            #expect(updated.savedBPM == 120)
        }
    }

    @Test func insertsMissingTempoAndMeterWithoutChangingFirstDelta() throws {
        let events: [UInt8] = [0x81, 0x00, 0x90, 60, 96, 1, 0x80, 60, 64, 0, 0xFF, 0x2F, 0]
        let original = smf(track: events)
        let edited = try MIDIFileWriter.editingMetadata(
            in: original, bpm: 96, timeSignature: TimeSignature(numerator: 3, denominator: 4))
        let tempo: [UInt8] = [0, 0xFF, 0x51, 3, 0x09, 0x89, 0x68]
        let meter: [UInt8] = [0, 0xFF, 0x58, 4, 3, 2, 24, 8]
        #expect(edited.data == smf(track: tempo + meter + events))
    }

    @Test(arguments: [false, true])
    func preservesEventBytesWhenAddingTempoAtTickZero(firstEventAtZero: Bool) throws {
        let first: [UInt8] = firstEventAtZero ? [0, 0x90, 60, 96, 0x83, 0x60] : [0x83, 0x60]
        let firstTempo: [UInt8] = [0xFF, 0x51, 3, 0x07, 0xA1, 0x20]
        let tail: [UInt8] = [1, 0xFF, 0x06, 1, 65, 0, 0x80, 60, 64, 0, 0xFF, 0x2F, 0]
        let oldLaterTempo: [UInt8] = [0x81, 0x00, 0xFF, 0x51, 3, 0x06, 0x1A, 0x80]
        let newTempo: [UInt8] = [0xFF, 0x51, 3, 0x09, 0x89, 0x68]
        let original = smf(track: first + firstTempo + oldLaterTempo + tail)
        let edited = try MIDIFileWriter.editingMetadata(in: original, bpm: 96, timeSignature: nil)
        let expected = [UInt8(0)] + newTempo + first + newTempo + Array(oldLaterTempo.prefix(2)) + newTempo + tail
        #expect(edited.data == smf(track: expected))
        let before = try MIDIFileReader.parse(data: original)
        let after = try MIDIFileReader.parse(data: edited.data)
        #expect(after.bpm == 96)
        #expect(after.tickEvents.map(\.absoluteTick) == before.tickEvents.map(\.absoluteTick))
    }

    @Test func patchesInitialTempoAfterOtherZeroTickEventsWithoutInsertingAnother() throws {
        let prefix: [UInt8] = [0, 0xFF, 0x06, 1, 65, 0, 0xC0, 4, 0, 5, 0, 0xF0, 1, 0xF7, 0x80, 0]
        let suffix: [UInt8] = [0, 0xFF, 0x2F, 0]
        let original = smf(track: prefix + [0xFF, 0x51, 3, 0x07, 0xA1, 0x20] + suffix)
        let edited = try MIDIFileWriter.editingMetadata(in: original, bpm: 96, timeSignature: nil)
        #expect(edited.data == smf(track: prefix + [0xFF, 0x51, 3, 0x09, 0x89, 0x68] + suffix))
    }

    private enum InvalidEditingTrack: CaseIterable {
        case runningAfterF0, runningAfterF7, runningAfterMeta
        case missingEnd, nonemptyEnd, dataAfterEnd, tooShort, tooLong
    }

    @Test(arguments: InvalidEditingTrack.allCases)
    @MainActor private func editingRejectsMalformedTracksWithoutWritingOriginal(kind: InvalidEditingTrack) async throws {
        try await withStore(mode: .dialog) { store, _, directory, _ in
            let note: [UInt8] = [0, 0x90, 60, 90]
            let off: [UInt8] = [5, 0x80, 60, 0]
            let end: [UInt8] = [0, 0xFF, 0x2F, 0]
            let running: [UInt8] = [1, 61, 90]
            var original: Data
            switch kind {
            case .runningAfterF0: original = smf(track: note + [0, 0xF0, 1, 0xF7] + running + off + end)
            case .runningAfterF7: original = smf(track: note + [0, 0xF7, 1, 0xF7] + running + off + end)
            case .runningAfterMeta: original = smf(track: note + [0, 0xFF, 0x06, 1, 65] + running + off + end)
            case .missingEnd: original = smf(track: note + off)
            case .nonemptyEnd: original = smf(track: note + off + [0, 0xFF, 0x2F, 1, 0])
            case .dataAfterEnd: original = smf(track: note + end + off)
            case .tooShort: original = smf(track: note + off + end) + Data(off)
            case .tooLong:
                original = smf(track: note + off + end)
                original[21] += 1
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("Impromptu_261210_100000.mid")
            // Register a legitimate file first so even a truncated replacement can be submitted.
            try smf(track: note + off + end).write(to: url)
            store.scanDiskFiles()
            let item = try #require(store.items.first)
            try original.write(to: url)
            if kind != .tooLong {
                #expect(try !MIDIFileReader.parse(url: url).tickEvents.isEmpty)
            }
            let result = store.editBPM(itemID: item.id, newBPM: 96,
                                       timeSignature: .init(numerator: 3, denominator: 4))
            #expect(throws: MIDIFileReader.ParseError.self) { try result.get() }
            #expect(try Data(contentsOf: url) == original)
            #expect(store.items.first?.savedBPM == item.savedBPM)
            #expect(store.items.first?.timeSignature == item.timeSignature)
        }
    }

    @Test(arguments: [false, true])
    @MainActor func midiEditPreservesExternalChangesAtReplacementAndRollback(changeCommittedFile: Bool) async throws {
        try await withStore(mode: .auto) { store, _, _, _ in
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: 110, source: "A")
            store.receiveMIDI(.noteOn(channel: 0, note: 65, velocity: 90), hostTime: 120, source: "B")
            store.stopRecording(hostTime: 130)
            await drainMainQueue()
            let item = try #require(store.items.first)
            let urls = item.savedURLs
            try #require(urls.count == 2)
            let firstOriginal = try Data(contentsOf: urls[0])
            let external = MIDIFileWriter.buildSMF(events: [], startHostTime: 0, bpm: 141)
            let result = store.editBPM(itemID: item.id, newBPM: 96, beforeReplacingEdit: { url in
                guard url == urls[1] else { return }
                #expect(try MIDIFileReader.parse(url: urls[0]).bpm == 96)
                if changeCommittedFile {
                    try external.write(to: urls[0], options: .atomic)
                }
                try external.write(to: url, options: .atomic)
            })
            guard case .failure(let error) = result, let error = error as? RecordingStore.EditError else {
                Issue.record("Expected an external edit conflict")
                return
            }
            if changeCommittedFile {
                guard case .rollbackConflict(_, let directories) = error else {
                    Issue.record("Expected rollback to preserve the external edit")
                    return
                }
                let backup = try #require(directories.first).appendingPathComponent("original")
                #expect(try Data(contentsOf: backup) == firstOriginal)
                #expect(try Data(contentsOf: urls[0]) == external)
            } else {
                guard case .fileChanged = error else {
                    Issue.record("Expected replacement to preserve the external edit")
                    return
                }
                #expect(try Data(contentsOf: urls[0]) == firstOriginal)
            }
            #expect(error.errorDescription != nil)
            #expect(try Data(contentsOf: urls[1]) == external)
            #expect(store.items.first?.savedBPM == item.savedBPM)
        }
    }

    @Test(arguments: [false, true])
    @MainActor func invalidMIDIEditLeavesOriginalOnDisk(formatOne: Bool) async throws {
        try await withStore(mode: .dialog) { store, _, directory, _ in
            var original = smf(track: [0, 0xFF, 0x2F, 0])
            if formatOne {
                original[9] = 1
            } else {
                original = smf(track: [0x81, 0x80, 0x80, 0x80, 0x00, 0xFF, 0x2F, 0])
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("Impromptu_261210_100002.mid")
            try original.write(to: url)
            store.scanDiskFiles()
            let item = try #require(store.items.first)
            let result = store.editBPM(itemID: item.id, newBPM: 96)
            #expect(throws: MIDIFileReader.ParseError.self) { try result.get() }
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test(arguments: [false, true])
    @MainActor func multiFileEditPreservesBothOriginalsOnFailure(duringReplacement: Bool) async throws {
        try await withStore(mode: .auto) { store, _, directory, _ in
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 90), hostTime: 110, source: "A")
            store.receiveMIDI(.noteOn(channel: 0, note: 65, velocity: 90), hostTime: 120, source: "B")
            store.stopRecording(hostTime: 130)
            await drainMainQueue()
            let item = try #require(store.items.first)
            let urls = item.savedURLs
            try #require(urls.count == 2)
            let originals = try urls.map { try Data(contentsOf: $0) }
            if duringReplacement {
                // Keep the staged directory searchable after the editor copies the file mode.
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: urls[1].path)
            }

            var stagedCount = 0
            let result = store.editBPM(itemID: item.id, newBPM: 96, writeStagedEdit: { data, url in
                stagedCount += 1
                if stagedCount == 2 {
                    #expect(try Data(contentsOf: urls[0]) == originals[0])
                    if duringReplacement {
                        // A directory can be staged but cannot rename over the second MIDI file.
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                        return
                    }
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                try data.write(to: url, options: .withoutOverwriting)
            })
            if duringReplacement {
                #expect(throws: POSIXError.self) { try result.get() }
            } else {
                #expect(throws: CocoaError.self) { try result.get() }
            }
            #expect(stagedCount == 2)
            #expect(try urls.map { try Data(contentsOf: $0) } == originals)
            #expect(store.items.first?.savedBPM == item.savedBPM)
            let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(!entries.contains { $0.hasPrefix(".impromptu-edit-") })

            _ = try store.editBPM(itemID: item.id, newBPM: 96).get()
            for url in urls {
                #expect(try MIDIFileReader.parse(url: url).bpm == 96)
            }
        }
    }

    @Test(arguments: [(3, 4, 1440), (6, 8, 1440), (7, 8, 1680), (2, 2, 1920)])
    func splitsScoreOnTimeSignatureBoundaries(numerator: Int, denominator: Int, expectedTicks: Int) throws {
        let measureTicks = UInt32(expectedTicks)
        let starts: [UInt32] = [0, measureTicks - 480, measureTicks, 2 * measureTicks]
        let events = starts.flatMap { start in
            [
                TickedMIDIEvent(event: .noteOn(channel: 0, note: 60, velocity: 90), absoluteTick: start),
                TickedMIDIEvent(event: .noteOff(channel: 0, note: 60), absoluteTick: start + 240)
            ]
        }
        let signature = TimeSignature(numerator: numerator, denominator: denominator)
        let json = ScoreRenderer.buildJSON(events: events, bpm: 120, timeSignature: signature)
        let jsonObject = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let score = try #require(jsonObject as? [String: Any])
        #expect(score["timeSignature"] as? [String: Int] == ["numerator": numerator, "denominator": denominator])
        let measures = try #require(score["measures"] as? [[String: Any]])
        #expect(measures.count == 3)
        let baseTicks: [String: UInt32] = ["w": 1920, "h": 960, "q": 480, "8": 240, "16": 120]
        var noteCounts: [Int] = []
        for measure in measures {
            let notes = try #require(measure["notes"] as? [[String: Any]])
            var total: UInt32 = 0
            var noteCount = 0
            for note in notes {
                let duration = try #require(note["duration"] as? String)
                let isRest = try #require(note["isRest"] as? Bool)
                let base = try #require(baseTicks[isRest ? String(duration.dropLast()) : duration])
                let dots = try #require(note["dots"] as? Int)
                total += dots == 0 ? base : base + base / 2
                if !isRest { noteCount += 1 }
            }
            #expect(total == measureTicks)
            noteCounts.append(noteCount)
        }
        #expect(noteCounts == [2, 1, 1])
    }

    private func smf(track: [UInt8]) -> Data {
        var result = MIDIFileWriter.buildSMF(events: [], startHostTime: 0, bpm: 120)
        let count = UInt32(track.count).bigEndian
        result.replaceSubrange(18..<22, with: withUnsafeBytes(of: count, Array.init))
        result.replaceSubrange(22..<result.count, with: track)
        return result
    }

    @MainActor
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func parse(_ events: [TimedMIDIEvent], start: UInt64) throws -> MIDIParseResult {
        try MIDIFileReader.parse(data: MIDIFileWriter.buildSMF(events: events, startHostTime: start, bpm: 120))
    }

    private func noteNumbers(_ result: MIDIParseResult) -> [UInt8] {
        result.tickEvents.compactMap {
            switch $0.event {
            case .noteOn(_, let note, _), .noteOff(_, let note): note
            default: nil
            }
        }
    }

    private func controllerNumbers(_ result: MIDIParseResult) -> [UInt8] {
        result.tickEvents.compactMap {
            guard case .controlChange(_, let controller, _) = $0.event else { return nil }
            return controller
        }
    }

    private func channel(of event: MIDIEvent) -> UInt8 {
        switch event {
        case .noteOn(let channel, _, _), .noteOff(let channel, _), .controlChange(let channel, _, _),
             .pitchBend(let channel, _), .aftertouch(let channel, _), .programChange(let channel, _): channel
        }
    }

    private func hostTicks(forNanoseconds nanoseconds: UInt64) -> UInt64 {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return nanoseconds * UInt64(timebase.denom) / UInt64(timebase.numer)
    }

    @MainActor
    private func withStore(
        mode: SettingsStore.SaveMode,
        now: @escaping @Sendable () -> Date = { Date() },
        midiSources: AnyPublisher<[MIDIInputSource], Never>? = nil,
        configureDefaults: (UserDefaults) -> Void = { _ in },
        applyLivePreset: @escaping (PresetRef) -> Void = { _ in },
        setMetronomeGrid: @escaping (MetronomeGrid?) -> Void = { _ in },
        _ body: (RecordingStore, TemplateManager, URL, SettingsStore) async throws -> Void
    ) async throws {
        let name = "net.ceinfactory.app.impromptu.recording-tests.\(UUID())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        configureDefaults(defaults)
        let manager = TemplateManager(storageDirectory: root.appendingPathComponent("Templates"), userDefaults: defaults)
        let directory = root.appendingPathComponent("Recordings")
        let settings = SettingsStore(defaults: defaults)
        settings.playRecordingSound = false
        let store = RecordingStore(templateManager: manager, settings: settings, midiSources: midiSources, saveDirectory: directory,
                                   saveMode: mode, now: now, applyLivePreset: {
                                       applyLivePreset($0.requested)
                                       return .loaded($0)
                                   },
                                   setMetronomeGrid: setMetronomeGrid)
        try await body(store, manager, directory, settings)
    }
}
