import Foundation

struct RecordingExclusions {
    var notes: Set<UInt8> = []
    var controllers: Set<UInt8> = []

    init(triggers: SettingsStore.DeviceTriggers, tempoControllers: Set<UInt8> = []) {
        controllers = tempoControllers  // Populated from the BPM knob mapping in Phase 8.
        for trigger in [triggers.start, triggers.stop].compactMap({ $0 }) {
            switch trigger.kind {
            case .note: notes.insert(trigger.number)
            case .cc: controllers.insert(trigger.number)
            }
        }
    }

    static func recordsController(_ controller: UInt8, excluding exclusions: Self?) -> Bool {
        controller != 0 && controller != 32 && exclusions?.controllers.contains(controller) != true
    }
}

/// Value-only recording path. Its live instance is owned by RecordingMIDIInput under the lock.
struct RecordingCapture {
    let startHostTime: UInt64
    private let channel: UInt8
    private let program: UInt8
    private let exclusions: [String: RecordingExclusions]
    private var tracks: [String: [TimedMIDIEvent]] = [:]

    init(startHostTime: UInt64, track: TrackConfig, exclusions: [String: RecordingExclusions] = [:]) {
        self.startHostTime = startHostTime
        channel = UInt8(min(max(track.channel, 1), 16) - 1)
        program = UInt8(min(max(track.preset.program, 0), 127))
        self.exclusions = exclusions
    }

    mutating func append(_ event: MIDIEvent, hostTime: UInt64, source: String) {
        guard hostTime >= startHostTime else { return }
        let excluded = exclusions[source]
        let normalized: MIDIEvent
        switch event {
        case .noteOn(_, let note, let velocity):
            guard excluded?.notes.contains(note) != true else { return }
            normalized = velocity > 0 ? .noteOn(channel: channel, note: note, velocity: velocity)
                                      : .noteOff(channel: channel, note: note)
        case .noteOff(_, let note):
            guard excluded?.notes.contains(note) != true else { return }
            normalized = .noteOff(channel: channel, note: note)
        case .controlChange(_, let controller, let value):
            guard RecordingExclusions.recordsController(controller, excluding: excluded) else { return }
            normalized = .controlChange(channel: channel, controller: controller, value: value)
        case .pitchBend(_, let value):
            normalized = .pitchBend(channel: channel, value: value)
        case .aftertouch(_, let pressure):
            normalized = .aftertouch(channel: channel, pressure: pressure)
        case .programChange(_, let program):
            normalized = .programChange(channel: channel, program: program)
        }
        tracks[source, default: []].append(TimedMIDIEvent(event: normalized, hostTime: hostTime))
    }

    func finishedTracks(stopHostTime: UInt64) -> [String: [TimedMIDIEvent]] {
        tracks.compactMapValues { track in
            var events = [TimedMIDIEvent(event: .programChange(channel: channel, program: program), hostTime: startHostTime)]
            var openNotes: [UInt8: Int] = [:]
            var hasNoteOn = false
            for timed in MIDIFileWriter.inPlaybackOrder(track) {
                // The detached capture contains only events accepted before Stop acquired the lock.
                guard timed.hostTime <= stopHostTime else { break }
                switch timed.event {
                case .noteOn(_, let note, _):
                    hasNoteOn = true
                    openNotes[note, default: 0] += 1
                case .noteOff(_, let note):
                    guard let count = openNotes[note], count > 0 else { continue }
                    openNotes[note] = count - 1
                default: break
                }
                events.append(timed)
            }
            guard hasNoteOn else { return nil }

            for (note, count) in openNotes.sorted(by: { $0.key < $1.key }) {
                for _ in 0..<count {
                    events.append(TimedMIDIEvent(event: .noteOff(channel: channel, note: note), hostTime: stopHostTime))
                }
            }
            return events
        }
    }
}
