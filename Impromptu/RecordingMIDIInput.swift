import Foundation

/// Serializes physical MIDI input and UI transport against one armed or recording session.
final class RecordingMIDIInput: @unchecked Sendable {
    struct Start {
        let id: UUID
        let hostTime: UInt64
        let date: Date
        let template: Template
        let effectiveTempo: Int
        let metronome: MetronomeGrid?
    }

    struct Stop {
        let start: Start
        let hostTime: UInt64
        let date: Date
        let capture: RecordingCapture
    }

    enum Result {
        case waiting(id: UUID, template: Template, effectiveTempo: Int, metronome: MetronomeGrid?)
        case started(Start)
        case templateChanged(Template)
        case tempoChanged(Int, metronome: MetronomeGrid?)
        case cancelledWaiting(UUID, template: Template)
        case stopped(UUID, template: Template)
        case learned(SettingsStore.TriggerEvent, SettingsStore.LearningTarget)
    }

    enum Control {
        case start(Date), stop(sessionID: UUID?)
    }

    private struct Active {
        let start: Start
        var capture: RecordingCapture
    }

    private struct Waiting {
        let id: UUID
        let armedHostTime: UInt64
        var template: Template
        var exclusions: [String: RecordingExclusions]
        var grids: [MetronomeGrid]
        var metronome: MetronomeGrid? { grids.last }
        var controllers: [String: [UInt8: BufferedController]] = [:]
        private var nextOrder = 0

        init(id: UUID, armedHostTime: UInt64, template: Template, exclusions: [String: RecordingExclusions],
             metronome: MetronomeGrid?) {
            self.id = id
            self.armedHostTime = armedHostTime
            self.template = template
            self.exclusions = exclusions
            grids = metronome.map { [$0] } ?? []
        }

        mutating func appendRetimedGrid(_ grid: MetronomeGrid) {
            if grid.origin == metronome?.origin { grids.removeLast() }
            grids.append(grid)
        }

        mutating func buffer(controller: UInt8, value: UInt8, source: String) {
            guard RecordingExclusions.recordsController(controller, excluding: exclusions[source]) else { return }
            controllers[source, default: [:]][controller] = BufferedController(value: value, order: nextOrder)
            nextOrder += 1
        }
    }

    private struct BufferedController {
        let value: UInt8
        let order: Int
    }

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var template: Template
    private var effectiveTempo: Int
    private var disabledSources: Set<String> = []
    private var triggers: [String: SettingsStore.DeviceTriggers] = [:]
    private var learningTarget: SettingsStore.LearningTarget?
    private var submittedLearnID: UUID?
    private var waiting: Waiting?
    private var active: Active?
    private var pendingStops: [Stop] = []
    private var lastStopHostTime: UInt64 = 0
    private var isShuttingDown = false

    init(template: Template, now: @escaping @Sendable () -> Date) {
        self.template = template
        effectiveTempo = template.tempo.bpm
        self.now = now
    }

    func updateTemplate(_ template: Template, onlyWhenNotRecording: Bool = false, publish: (Result) -> Void) -> Bool {
        lock.withLock {
            guard !isShuttingDown, !onlyWhenNotRecording || active == nil else { return false }
            let changed = self.template != template
            self.template = template
            guard active == nil, changed || effectiveTempo != template.tempo.bpm else { return true }
            let tempoChanged = effectiveTempo != template.tempo.bpm
            effectiveTempo = template.tempo.bpm
            if var waiting {
                waiting.template = template
                waiting.exclusions = snapshotExclusions()
                switch template.recordingStartMode {
                case .firstNote:
                    let base = MetronomeGrid(template: template, origin: waiting.armedHostTime)
                    if let base, let previous = waiting.metronome {
                        if tempoChanged {
                            waiting.appendRetimedGrid(previous.retimed(to: effectiveTempo, meter: template.timeSignature,
                                                                      at: mach_absolute_time()))
                        } else if !base.hasSameTiming(as: previous) {
                            waiting.grids = [base]
                        }
                    } else {
                        waiting.grids = base.map { [$0] } ?? []
                    }
                    self.waiting = waiting
                    publish(.waiting(id: waiting.id, template: template, effectiveTempo: effectiveTempo,
                                     metronome: waiting.metronome))
                case .immediate:
                    let time = mach_absolute_time()
                    let grid = MetronomeGrid(template: template, origin: time, bpm: effectiveTempo)
                    waiting.grids = grid.map { [$0] } ?? []
                    beginRecording(from: waiting, at: time, publish: publish)
                }
            } else {
                publish(.templateChanged(template))
            }
            return true
        }
    }

    func updateRouting(
        disabledSources: Set<String>,
        learningTarget: SettingsStore.LearningTarget?,
        triggers: [String: SettingsStore.DeviceTriggers]
    ) {
        lock.withLock {
            if self.learningTarget?.id != learningTarget?.id { submittedLearnID = nil }
            self.disabledSources = disabledSources
            self.learningTarget = learningTarget
            self.triggers = triggers
        }
    }

    // publish only submits a value to the main queue. Enqueueing under the lock preserves transport order.
    func receive(
        _ event: MIDIEvent, hostTime: UInt64, source: String,
        play: (MIDIEvent) -> Void, publish: (Result) -> Void
    ) {
        lock.withLock {
            guard !isShuttingDown else { return }
            if let target = learningTarget, target.sourceName == source {
                let (trigger, pressed) = Self.triggerInput(event)
                if let trigger, submittedLearnID != target.id,
                   (target.role == .bpmKnob ? trigger.kind == .cc : pressed) {
                    submittedLearnID = target.id
                    publish(.learned(trigger, target))
                }
                play(event)
                return
            }
            guard !disabledSources.contains(source) else { return }
            play(event)

            let time = hostTime == 0 ? mach_absolute_time() : hostTime
            if let mapping = triggers[source] {
                if case .controlChange(_, let controller, let value) = event, controller == mapping.bpmKnobCC {
                    adjustTempo(value, at: time, publish: publish)
                    return
                }
                let (trigger, pressed) = Self.triggerInput(event)
                if let trigger, trigger == mapping.start {
                    if pressed { start(at: time, date: now(), publish: publish) }
                    return
                }
                if let trigger, trigger == mapping.stop {
                    if pressed { stop(at: time, publish: publish) }
                    return
                }
            }
            if let armedHostTime = waiting?.armedHostTime, time >= armedHostTime {
                switch event {
                case .controlChange(_, let controller, let value):
                    waiting?.buffer(controller: controller, value: value, source: source)
                case .noteOn(_, let note, let velocity):
                    if velocity > 0, let waiting, waiting.exclusions[source]?.notes.contains(note) != true {
                        beginRecording(from: waiting, at: time, publish: publish)
                    }
                default: break
                }
            }
            // The file origin can precede the actual first note. Keep rejecting late
            // packets from before the transition, as in a first-note session without clicks.
            if let start = active?.start.hostTime, time >= start {
                active?.capture.append(event, hostTime: time, source: source)
            }
        }
    }

    func control(_ control: Control, hostTime: UInt64?, publish: (Result) -> Void) {
        lock.withLock {
            guard !isShuttingDown else { return }
            let time = hostTime ?? mach_absolute_time()
            switch control {
            case .start(let date): start(at: time, date: date, publish: publish)
            case .stop(let sessionID):
                guard sessionID == nil || (active?.start.id ?? waiting?.id) == sessionID else { return }
                stop(at: time, publish: publish)
            }
        }
    }

    func takeStoppedRecording(id: UUID) -> Stop? {
        lock.withLock {
            guard pendingStops.first?.start.id == id else { return nil }
            return pendingStops.removeFirst()
        }
    }

    func finishForTermination() -> [Stop] {
        lock.withLock {
            isShuttingDown = true
            waiting = nil
            active = nil
            let stopped = pendingStops
            pendingStops = []
            return stopped
        }
    }

    // Called only under lock.
    private func start(at time: UInt64, date: Date, publish: (Result) -> Void) {
        guard active == nil, waiting == nil, time >= lastStopHostTime,
              let track = template.tracks.first else { return }
        let id = UUID()
        let exclusions = snapshotExclusions()
        let metronome = MetronomeGrid(template: template, origin: time, bpm: effectiveTempo)
        if template.recordingStartMode == .firstNote {
            waiting = Waiting(id: id, armedHostTime: time, template: template, exclusions: exclusions,
                              metronome: metronome)
            publish(.waiting(id: id, template: template, effectiveTempo: effectiveTempo, metronome: metronome))
            return
        }
        let start = Start(id: id, hostTime: time, date: date, template: template,
                          effectiveTempo: effectiveTempo, metronome: metronome)
        active = Active(start: start, capture: RecordingCapture(startHostTime: time, track: track, exclusions: exclusions))
        publish(.started(start))
    }

    // Called only under lock. Seed every device at the shared origin before the triggering note is appended.
    private func beginRecording(from waiting: Waiting, at time: UInt64, publish: (Result) -> Void) {
        guard let track = waiting.template.tracks.first else { return }
        let start = Start(id: waiting.id, hostTime: time, date: now(), template: waiting.template,
                          effectiveTempo: effectiveTempo, metronome: waiting.metronome)
        let fileOrigin = MetronomeGrid.fileOrigin(forFirstNote: time, grids: waiting.grids)
        var capture = RecordingCapture(startHostTime: fileOrigin, track: track, exclusions: waiting.exclusions)
        for (source, controllers) in waiting.controllers where !disabledSources.contains(source) {
            let liveExclusions = exclusions(for: source)
            // Preserve the arrival order of the last values, including related CC sequences.
            for (controller, buffered) in controllers.sorted(by: { $0.value.order < $1.value.order })
            where RecordingExclusions.recordsController(controller, excluding: liveExclusions) {
                capture.append(.controlChange(channel: 0, controller: controller, value: buffered.value),
                               hostTime: fileOrigin, source: source)
            }
        }
        self.waiting = nil
        active = Active(start: start, capture: capture)
        publish(.started(start))
    }

    private func snapshotExclusions() -> [String: RecordingExclusions] {
        triggers.mapValues { RecordingExclusions(triggers: $0) }
    }

    private func exclusions(for source: String) -> RecordingExclusions {
        RecordingExclusions(triggers: triggers[source] ?? .init())
    }

    static func decodeDelta(_ value: UInt8) -> Int {
        guard value != 64, value < 128 else { return 0 }
        return value < 64 ? Int(value) : Int(value) - 128
    }

    private func adjustTempo(_ value: UInt8, at time: UInt64, publish: (Result) -> Void) {
        guard active == nil, time >= (waiting?.armedHostTime ?? lastStopHostTime) else { return }
        let bpm = min(max(effectiveTempo + Self.decodeDelta(value), 40), 240)
        guard bpm != effectiveTempo else { return }
        effectiveTempo = bpm
        let grid = waiting?.metronome?.retimed(to: bpm, at: time)
        if let grid { waiting?.appendRetimedGrid(grid) }
        publish(.tempoChanged(bpm, metronome: grid))
    }

    // Detach the old buffer before the next input can acquire the lock.
    private func stop(at time: UInt64, publish: (Result) -> Void) {
        if let waiting {
            guard time >= waiting.armedHostTime else { return }
            self.waiting = nil
            lastStopHostTime = time
            effectiveTempo = template.tempo.bpm
            publish(.cancelledWaiting(waiting.id, template: template))
            return
        }
        guard let finished = active, time >= finished.start.hostTime else { return }
        active = nil
        lastStopHostTime = time
        // Keep the finalized capture available until main queue delivery or termination claims it.
        pendingStops.append(Stop(start: finished.start, hostTime: time, date: now(),
                                 capture: finished.capture))
        effectiveTempo = template.tempo.bpm
        publish(.stopped(finished.start.id, template: template))
    }

    private static func triggerInput(_ event: MIDIEvent) -> (SettingsStore.TriggerEvent?, pressed: Bool) {
        switch event {
        case .noteOn(_, let note, let velocity): (.init(kind: .note, number: note), velocity > 0)
        case .noteOff(_, let note): (.init(kind: .note, number: note), false)
        case .controlChange(_, let controller, let value): (.init(kind: .cc, number: controller), value > 0)
        default: (nil, false)
        }
    }
}
