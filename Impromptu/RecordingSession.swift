import Foundation
import Observation

@MainActor
@Observable
final class RecordingSession {
    enum State: Equatable {
        case idle, waitingForFirstNote, recording, stopped
    }

    private(set) var template: Template
    private(set) var effectiveTempo: Int
    private(set) var state: State = .idle
    private(set) var startedAt: Date?

    init(template: Template) {
        self.template = template
        effectiveTempo = template.tempo.bpm
    }

    func waitForFirstNote(template: Template) {
        self.template = template
        effectiveTempo = template.tempo.bpm
        startedAt = nil
        state = .waitingForFirstNote
    }

    func cancelWaiting() {
        state = .idle
    }

    func start(template: Template, at date: Date) {
        self.template = template
        effectiveTempo = template.tempo.bpm
        startedAt = date
        state = .recording
    }

    func stop() {
        state = .stopped
    }
}
