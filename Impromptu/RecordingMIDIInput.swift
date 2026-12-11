import Foundation
import CoreMIDI

/// Serializes physical MIDI input and UI transport against one armed or recording session.
final class RecordingMIDIInput: @unchecked Sendable {
    struct Start {
        let id: UUID
        let hostTime: UInt64
        let date: Date
        let template: Template
        var resolvedPreset: ResolvedSoundFontPreset?
        let effectiveTempo: Int
        let metronome: MetronomeGrid?
        fileprivate var presetUpdateID: UUID?
    }

    struct Stop {
        var start: Start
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
        // A nil trigger cancels this specific request through the same ordered main-actor result.
        case learned(SettingsStore.TriggerEvent?, SettingsStore.LearningTarget)
    }

    enum Control {
        case start(Date), stop(sessionID: UUID?)
    }

    struct PresetUpdate {
        let selected: ResolvedSoundFontPreset
        fileprivate let id: UUID
        fileprivate let previous: ResolvedSoundFontPreset?
    }

    enum TemplateUpdate {
        case rejected, updated, deferred, load(PresetUpdate)
    }

    @MainActor
    final class AuditionRestore {
        fileprivate var sessionID: UUID?
        fileprivate(set) var needsCanonicalRefresh = false

        init(sessionID: UUID) { self.sessionID = sessionID }
    }

    // Scoped to the synchronous refresh that ends an editor audition on session entry.
    @TaskLocal static var auditionRestore: AuditionRestore?

    private struct Active {
        var start: Start
        let earliestStopHostTime: UInt64
        var capture: RecordingCapture
        let liveScoreExclusions: [String: RecordingExclusions]?
    }

    private struct Waiting {
        struct Timing {
            let grid: MetronomeGrid
            let bpm: Int
            let meter: TimeSignature
        }

        let id: UUID
        let armedHostTime: UInt64
        var template: Template
        var exclusions: [String: RecordingExclusions]
        var timings: [Timing] = []
        var metronome: MetronomeGrid? { timings.last?.grid }
        var controllers: [String: [UInt8: BufferedController]] = [:]
        private var nextOrder = 0

        init(id: UUID, armedHostTime: UInt64, template: Template, exclusions: [String: RecordingExclusions],
             metronome: MetronomeGrid?, bpm: Int) {
            self.id = id
            self.armedHostTime = armedHostTime
            self.template = template
            self.exclusions = exclusions
            resetTiming(metronome, bpm: bpm)
        }

        mutating func resetTiming(_ grid: MetronomeGrid?, bpm: Int) {
            timings = grid.map { [Timing(grid: $0, bpm: bpm, meter: template.timeSignature)] } ?? []
        }

        mutating func appendRetimedGrid(_ grid: MetronomeGrid, bpm: Int) {
            if grid.origin == metronome?.origin { timings.removeLast() }
            timings.append(Timing(grid: grid, bpm: bpm, meter: template.timeSignature))
        }

        mutating func buffer(controller: UInt8, value: UInt8, source: String, endpoint: MIDIEndpointRef?) {
            guard RecordingExclusions.recordsController(controller, excluding: exclusions[source]) else { return }
            controllers[source, default: [:]][controller] = BufferedController(value: value, order: nextOrder,
                                                                               endpoint: endpoint)
            nextOrder += 1
        }
    }

    private struct BufferedController {
        let value: UInt8
        let order: Int
        let endpoint: MIDIEndpointRef?
    }

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var template: Template
    private var resolvedPreset: ResolvedSoundFontPreset?
    private var effectiveTempo: Int
    struct Routing {
        var endpointNames: [MIDIEndpointRef: String] = [:]
        var availableSources: Set<String>?
        var disabledSources: Set<String> = []
        var triggers: [String: SettingsStore.DeviceTriggers] = [:]
        var learningTarget: SettingsStore.LearningTarget?
    }

    private var routing = Routing()
    // Covers both the armed and recording states. Cleared when the take ends.
    private var takeSourceNames: [MIDIEndpointRef: String] = [:]
    private var submittedLearnID: UUID?
    private var waiting: Waiting?
    private var active: Active?
    private var liveScoreFeed = LiveScoreFeed()
    private var pendingStops: [Stop] = []
    private var lastStopHostTime: UInt64 = 0
    private var isShuttingDown = false
    private var presetUpdateID: UUID?

    init(template: Template, resolvedPreset: ResolvedSoundFontPreset?, now: @escaping @Sendable () -> Date) {
        self.template = template
        self.resolvedPreset = resolvedPreset
        effectiveTempo = template.tempo.bpm
        self.now = now
    }

    func updateTemplate(
        _ template: Template, loading preset: ResolvedSoundFontPreset?,
        onlyWhenNotRecording: Bool, publish: (Result) -> Void
    ) -> TemplateUpdate {
        lock.withLock {
            guard !isShuttingDown, !onlyWhenNotRecording || active == nil else { return .rejected }
            var update: TemplateUpdate = .updated
            if let preset {
                if active == nil {
                    update = .load(installPreset(preset))
                } else {
                    update = .deferred
                }
            }
            applyTemplate(template, at: mach_absolute_time(), publish: publish)
            return update
        }
    }

    @MainActor
    func updateIdlePreset(_ preset: ResolvedSoundFontPreset) -> PresetUpdate? {
        let restore = Self.auditionRestore
        let sessionID = restore?.sessionID
        restore?.sessionID = nil
        return lock.withLock {
            guard !isShuttingDown else { return nil }
            if let active {
                guard active.start.id == sessionID,
                      let snapshot = active.start.resolvedPreset else { return nil }
                restore?.needsCanonicalRefresh = preset != snapshot
                let update = installPreset(snapshot)
                // Let the existing completion reconcile this take even if Stop arrives during the load.
                self.active?.start.presetUpdateID = update.id
                return update
            }
            if let waiting {
                guard waiting.id == sessionID,
                      let snapshot = resolvedPreset else { return nil }
                restore?.needsCanonicalRefresh = preset != snapshot
                return installPreset(snapshot)
            }
            return installPreset(preset)
        }
    }

    // Called under lock by the main actor's synchronous preset change paths.
    private func installPreset(_ preset: ResolvedSoundFontPreset) -> PresetUpdate {
        let update = PresetUpdate(selected: preset, id: UUID(), previous: resolvedPreset)
        resolvedPreset = preset
        presetUpdateID = update.id
        return update
    }

    func finishPresetUpdate(_ update: PresetUpdate, with load: SoundFontPresetLoad) {
        lock.withLock {
            guard presetUpdateID == update.id else { return }
            presetUpdateID = nil
            let applied = load.applied ?? update.previous
            guard applied != resolvedPreset else { return }
            resolvedPreset = applied
            if active?.start.presetUpdateID == update.id { active?.start.resolvedPreset = applied }
            // A take can stop while the main actor is loading. Only takes started under this update qualify.
            for index in pendingStops.indices.reversed() {
                guard pendingStops[index].start.presetUpdateID == update.id else { break }
                pendingStops[index].start.resolvedPreset = applied
            }
        }
    }

    func resolvedPreset(for start: Start) -> ResolvedSoundFontPreset? {
        lock.withLock {
            // The main queue observes starts and stops in input order. Use the reconciled value for this session.
            if let active, active.start.id == start.id { return active.start.resolvedPreset }
            if let stopped = pendingStops.first, stopped.start.id == start.id { return stopped.start.resolvedPreset }
            return start.resolvedPreset
        }
    }

    // Called only under lock.
    private func applyTemplate(_ template: Template, at time: UInt64, publish: (Result) -> Void) {
        let changed = self.template != template
        self.template = template
        guard active == nil, changed || effectiveTempo != template.tempo.bpm else { return }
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
                                                                  at: time), bpm: effectiveTempo)
                    } else if !base.hasSameTiming(as: previous) {
                        waiting.resetTiming(base, bpm: effectiveTempo)
                    }
                } else {
                    waiting.resetTiming(base, bpm: effectiveTempo)
                }
                self.waiting = waiting
                publish(.waiting(id: waiting.id, template: template, effectiveTempo: effectiveTempo,
                                 metronome: waiting.metronome))
            case .immediate:
                let grid = MetronomeGrid(template: template, origin: time, bpm: effectiveTempo)
                waiting.resetTiming(grid, bpm: effectiveTempo)
                beginRecording(from: waiting, at: time, earliestStopHostTime: waiting.armedHostTime,
                               publish: publish)
            }
        } else {
            publish(.templateChanged(template))
        }
    }

    @MainActor
    func sourceNamesForRoutingUpdate() -> Set<String> {
        lock.withLock {
            // A callback can start a take while settings are being resolved. It can only
            // pin names from the current catalog, so include those along with existing pins.
            Set(routing.endpointNames.values).union(takeSourceNames.values)
        }
    }

    func updateRouting(_ routing: Routing) {
        lock.withLock {
            if self.routing.learningTarget?.id != routing.learningTarget?.id { submittedLearnID = nil }
            self.routing = routing
        }
    }

    func receive(
        from endpoint: MIDIEndpointRef, events: MIDIManager.PacketEvents,
        play: @escaping (MIDIEvent) -> Void, publish: @escaping (Result) -> Void
    ) {
        lock.withLock {
            guard !isShuttingDown, let currentName = routing.endpointNames[endpoint] else { return }
            events { event, hostTime in
                let time = hostTime == 0 ? mach_absolute_time() : hostTime
                deliver(event, at: time, source: currentName, endpoint: endpoint, play: play, publish: publish)
            }
        }
    }

    // publish only submits a value to the main queue. Enqueueing under the lock preserves transport order.
    func receive(
        _ event: MIDIEvent, hostTime: UInt64, source: String,
        play: (MIDIEvent) -> Void, publish: (Result) -> Void
    ) {
        lock.withLock {
            guard !isShuttingDown, routing.availableSources?.contains(source) != false else { return }
            let time = hostTime == 0 ? mach_absolute_time() : hostTime
            deliver(event, at: time, source: source, play: play, publish: publish)
        }
    }

    // Called only under lock.
    private func deliver(
        _ event: MIDIEvent, at time: UInt64, source currentName: String, endpoint: MIDIEndpointRef? = nil,
        play: (MIDIEvent) -> Void, publish: (Result) -> Void
    ) {
        let pinnedName = endpoint.flatMap { takeSourceNames[$0] }
        let source = pinnedName ?? currentName
        if let endpoint, pinnedName == nil, active != nil || waiting != nil {
            takeSourceNames[endpoint] = currentName
        }
        let disabled = isDisabled(source: source, currentName: currentName)
        let (trigger, pressed) = Self.triggerInput(event)
        let pinnedMapping = routing.triggers[source]
        let currentMapping = source == currentName ? nil : routing.triggers[currentName]
        if active == nil, waiting == nil,
           let target = routing.learningTarget, target.sourceName == source || target.sourceName == currentName,
           submittedLearnID != target.id {
            if let trigger, trigger != pinnedMapping?.start, trigger != pinnedMapping?.stop,
               trigger != currentMapping?.start, trigger != currentMapping?.stop,
               target.role == .bpmKnob ? trigger.kind == .cc : pressed {
                submittedLearnID = target.id
                publish(.learned(trigger, target))
                play(event)
                return
            }
        }
        guard !disabled else { return }
        play(event)

        let pinnedRole = trigger.flatMap { Self.mappedRole(for: $0, in: pinnedMapping) }
        let currentRole = trigger.flatMap { Self.mappedRole(for: $0, in: currentMapping) }
        // A rename can give one event two roles. Keep Stop usable during the take.
        let role = pinnedRole == .stop ? pinnedRole : currentRole ?? pinnedRole
        if let role {
            switch role {
            case .start:
                if pressed { start(at: time, date: now(), publish: publish) }
            case .stop:
                if pressed { stop(at: time, publish: publish) }
            case .bpmKnob:
                if case .controlChange(_, _, let value) = event { adjustTempo(value, at: time, publish: publish) }
            }
            return
        }
        if let armedHostTime = waiting?.armedHostTime, time >= armedHostTime {
            switch event {
            case .controlChange(_, let controller, let value):
                waiting?.buffer(controller: controller, value: value, source: source, endpoint: endpoint)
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
            if let exclusions = active?.liveScoreExclusions, let origin = active?.capture.startHostTime, time >= origin,
               let note = LiveScoreFeed.Event(event, elapsedHostTime: time - origin, source: source),
               exclusions[source]?.notes.contains(note.note) != true {
                liveScoreFeed.append(note)
            }
        }
    }

    func control(_ control: Control, hostTime: UInt64?, publish: (Result) -> Void) {
        lock.withLock {
            guard !isShuttingDown else { return }
            let time = hostTime ?? mach_absolute_time()
            deliver(control, at: time, publish: publish)
        }
    }

    private func deliver(_ control: Control, at time: UInt64, publish: (Result) -> Void) {
        switch control {
        case .start(let date): start(at: time, date: date, publish: publish)
        case .stop(let sessionID):
            guard sessionID == nil || (active?.start.id ?? waiting?.id) == sessionID else { return }
            stop(at: time, publish: publish)
        }
    }

    @MainActor
    func drainLiveScore(id: UUID, into spare: inout LiveScoreFeed) {
        lock.withLock {
            guard active?.start.id == id, liveScoreFeed.count > 0 else { return }
            swap(&liveScoreFeed, &spare)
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
            presetUpdateID = nil
            waiting = nil
            active = nil
            takeSourceNames = [:]
            let stopped = pendingStops
            pendingStops = []
            return stopped
        }
    }

    // Called only under lock.
    private func cancelLearning(publish: (Result) -> Void) {
        guard let target = routing.learningTarget, submittedLearnID != target.id else { return }
        submittedLearnID = target.id
        publish(.learned(nil, target))
    }

    private func start(at time: UInt64, date: Date, publish: (Result) -> Void) {
        guard active == nil, waiting == nil, time >= lastStopHostTime,
              var track = template.tracks.first else { return }
        cancelLearning(publish: publish)
        let id = UUID()
        takeSourceNames = routing.endpointNames
        let exclusions = snapshotExclusions()
        let metronome = MetronomeGrid(template: template, origin: time, bpm: effectiveTempo)
        if template.recordingStartMode == .firstNote {
            waiting = Waiting(id: id, armedHostTime: time, template: template, exclusions: exclusions,
                              metronome: metronome, bpm: effectiveTempo)
            publish(.waiting(id: id, template: template, effectiveTempo: effectiveTempo, metronome: metronome))
            return
        }
        if let resolvedPreset { track.preset = resolvedPreset.reference }
        let start = Start(id: id, hostTime: time, date: date, template: template,
                          resolvedPreset: resolvedPreset, effectiveTempo: effectiveTempo, metronome: metronome,
                          presetUpdateID: presetUpdateID)
        liveScoreFeed.reset()
        active = Active(start: start, earliestStopHostTime: time,
                        capture: RecordingCapture(startHostTime: time, track: track, exclusions: exclusions),
                        liveScoreExclusions: template.liveScoreMode != .off ? exclusions : nil)
        publish(.started(start))
    }

    // Called only under lock. Seed every device at the shared origin before the triggering note is appended.
    private func beginRecording(
        from waiting: Waiting, at time: UInt64, earliestStopHostTime: UInt64? = nil, publish: (Result) -> Void
    ) {
        guard var track = waiting.template.tracks.first else { return }
        cancelLearning(publish: publish)
        if let resolvedPreset { track.preset = resolvedPreset.reference }
        let timing = waiting.timings.last(where: { $0.grid.origin <= time }) ?? waiting.timings.first
        let fileOrigin = timing?.grid.barStart(containing: time) ?? time
        // A pending retime only takes effect at its first click. Freeze the grid
        // and the SMF tempo together when the first note starts the take.
        var recordingTemplate = waiting.template
        if let timing { recordingTemplate.timeSignature = timing.meter }
        let start = Start(id: waiting.id, hostTime: time, date: now(), template: recordingTemplate,
                          resolvedPreset: resolvedPreset, effectiveTempo: timing?.bpm ?? effectiveTempo,
                          metronome: timing?.grid,
                          presetUpdateID: presetUpdateID)
        var capture = RecordingCapture(startHostTime: fileOrigin, track: track, exclusions: waiting.exclusions)
        for (source, controllers) in waiting.controllers {
            guard !routing.disabledSources.contains(source) else { continue }
            let liveExclusions = exclusions(for: source)
            // Preserve the arrival order of the last values, including related CC sequences.
            for (controller, buffered) in controllers.sorted(by: { $0.value.order < $1.value.order }) {
                let currentName = buffered.endpoint.flatMap { routing.endpointNames[$0] } ?? source
                guard RecordingExclusions.recordsController(controller, excluding: liveExclusions) else { continue }
                if currentName != source {
                    let cc = SettingsStore.TriggerEvent(kind: .cc, number: controller)
                    guard !routing.disabledSources.contains(currentName),
                          Self.mappedRole(for: cc, in: routing.triggers[currentName]) == nil else { continue }
                }
                capture.append(.controlChange(channel: 0, controller: controller, value: buffered.value),
                               hostTime: fileOrigin, source: source)
            }
        }
        self.waiting = nil
        liveScoreFeed.reset()
        active = Active(start: start, earliestStopHostTime: earliestStopHostTime ?? time, capture: capture,
                        liveScoreExclusions: start.template.liveScoreMode != .off ? waiting.exclusions : nil)
        publish(.started(start))
    }

    private func snapshotExclusions() -> [String: RecordingExclusions] {
        routing.triggers.mapValues { RecordingExclusions(triggers: $0) }
    }

    private func exclusions(for source: String) -> RecordingExclusions {
        RecordingExclusions(triggers: routing.triggers[source] ?? .init())
    }

    private func isDisabled(source: String, currentName: String) -> Bool {
        routing.disabledSources.contains(source) || (source != currentName && routing.disabledSources.contains(currentName))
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
        let grid = waiting?.metronome?.retimed(to: bpm, meter: waiting?.template.timeSignature, at: time)
        if let grid { waiting?.appendRetimedGrid(grid, bpm: bpm) }
        publish(.tempoChanged(bpm, metronome: grid))
    }

    // Detach the old buffer before the next input can acquire the lock.
    private func stop(at time: UInt64, publish: (Result) -> Void) {
        if let waiting {
            guard time >= waiting.armedHostTime else { return }
            self.waiting = nil
            takeSourceNames = [:]
            lastStopHostTime = time
            effectiveTempo = template.tempo.bpm
            publish(.cancelledWaiting(waiting.id, template: template))
            return
        }
        // A template switch can promote the same waiting session before an already stamped Stop arrives.
        guard let finished = active, time >= finished.earliestStopHostTime else { return }
        active = nil
        takeSourceNames = [:]
        lastStopHostTime = max(time, finished.start.hostTime)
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

    private static func mappedRole(
        for trigger: SettingsStore.TriggerEvent, in mapping: SettingsStore.DeviceTriggers?
    ) -> SettingsStore.LearningTarget.Role? {
        guard let mapping else { return nil }
        if trigger.kind == .cc, trigger.number == mapping.bpmKnobCC { return .bpmKnob }
        if trigger == mapping.start { return .start }
        if trigger == mapping.stop { return .stop }
        return nil
    }
}
