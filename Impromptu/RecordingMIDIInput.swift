import Foundation

/// Serializes physical MIDI input and UI transport against one active capture.
final class RecordingMIDIInput: @unchecked Sendable {
    struct Start {
        let id = UUID()
        let hostTime: UInt64
        let date: Date
        let template: Template
    }

    struct Stop {
        let start: Start
        let hostTime: UInt64
        let date: Date
        let capture: RecordingCapture
        let fileInfo: MIDIFileInfo
    }

    enum Result {
        case started(Start)
        case stopped(UUID)
        case learned(SettingsStore.TriggerEvent, SettingsStore.LearningTarget)
    }

    enum Control {
        case start(Date), stop(sessionID: UUID?)
    }

    private struct Active {
        let start: Start
        var capture: RecordingCapture
    }

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var templates: [Template]
    private var selectedTemplateID: UUID
    private var disabledSources: Set<String> = []
    private var triggers: [String: SettingsStore.DeviceTriggers] = [:]
    private var learningTarget: SettingsStore.LearningTarget?
    private var submittedLearnID: UUID?
    private var fileInfo = MIDIFileInfo.empty
    private var active: Active?
    private var pendingStops: [Stop] = []
    private var lastStopHostTime: UInt64 = 0
    private var isShuttingDown = false

    init(template: Template, now: @escaping @Sendable () -> Date) {
        templates = [template]
        selectedTemplateID = template.id
        self.now = now
    }

    func updateTemplates(_ templates: [Template]) {
        lock.withLock { self.templates = templates }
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

    func updateFileInfo(_ info: MIDIFileInfo) {
        lock.withLock { fileInfo = info }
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
                if pressed, let trigger, submittedLearnID != target.id {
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
            active?.capture.append(event, hostTime: time, source: source)
        }
    }

    func control(_ control: Control, hostTime: UInt64?, publish: (Result) -> Void) {
        lock.withLock {
            guard !isShuttingDown else { return }
            let time = hostTime ?? mach_absolute_time()
            switch control {
            case .start(let date): start(at: time, date: date, publish: publish)
            case .stop(let sessionID):
                guard sessionID == nil || active?.start.id == sessionID else { return }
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
            active = nil
            let stopped = pendingStops
            pendingStops = []
            return stopped
        }
    }

    // Called only under lock.
    private func start(at time: UInt64, date: Date, publish: (Result) -> Void) {
        guard active == nil, time >= lastStopHostTime,
              let template = templates.first(where: { $0.id == selectedTemplateID })
                  ?? templates.first(where: \.isDefault) ?? templates.first,
              let track = template.tracks.first else { return }
        selectedTemplateID = template.id
        let start = Start(hostTime: time, date: date, template: template)
        let exclusions = triggers.mapValues { RecordingExclusions(triggers: $0) }
        active = Active(start: start, capture: RecordingCapture(startHostTime: time, track: track, exclusions: exclusions))
        publish(.started(start))
    }

    // Detach the old buffer before the next input can acquire the lock.
    private func stop(at time: UInt64, publish: (Result) -> Void) {
        guard let finished = active, time >= finished.start.hostTime else { return }
        active = nil
        lastStopHostTime = time
        // Keep the finalized capture available until main queue delivery or termination claims it.
        pendingStops.append(Stop(start: finished.start, hostTime: time, date: now(),
                                 capture: finished.capture, fileInfo: fileInfo))
        publish(.stopped(finished.start.id))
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
