import Foundation
import Observation

@MainActor
@Observable
final class RecordingSession {
    enum State: Equatable {
        case idle, waitingForFirstNote, recording
    }

    private(set) var template: Template
    private(set) var effectiveTempo: Int
    private(set) var state: State = .idle
    private(set) var startedAt: Date?
    private(set) var resolvedPreset: ResolvedSoundFontPreset?

    init(template: Template) {
        self.template = template
        effectiveTempo = template.tempo.bpm
    }

    func waitForFirstNote(template: Template, effectiveTempo: Int) {
        self.template = template
        self.effectiveTempo = effectiveTempo
        startedAt = nil
        resolvedPreset = nil
        state = .waitingForFirstNote
    }

    func updateTempo(_ bpm: Int) {
        effectiveTempo = bpm
    }

    func start(template: Template, effectiveTempo: Int, resolvedPreset: ResolvedSoundFontPreset?, at date: Date) {
        self.resolvedPreset = resolvedPreset
        self.template = template
        self.effectiveTempo = effectiveTempo
        startedAt = date
        state = .recording
    }

    func reset(to template: Template) {
        self.template = template
        effectiveTempo = template.tempo.bpm
        startedAt = nil
        resolvedPreset = nil
        state = .idle
    }
}
