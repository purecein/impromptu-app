import Foundation

struct Template: Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var isDefault: Bool
    var tempo: Tempo
    var timeSignature: TimeSignature
    var metronomeEnabled: Bool
    var recordingStartMode: RecordingStartMode
    var liveScoreMode: LiveScoreMode
    var tracks: [TrackConfig]

    static func makeDefault(id: UUID = UUID()) -> Self {
        Self(
            id: id,
            name: "Default",
            isDefault: true,
            tempo: Tempo(bpm: 120, isFreeTempo: false),
            timeSignature: TimeSignature(numerator: 4, denominator: 4),
            metronomeEnabled: false,
            recordingStartMode: .immediate,
            liveScoreMode: .off,
            tracks: [TrackConfig(
                name: "Piano",
                channel: 1,
                kind: .instrument,
                preset: PresetRef(fontId: "builtin:dls", bank: 0, program: 0, name: "Acoustic Grand Piano")
            )]
        )
    }
}

struct Tempo: Codable, Equatable, Sendable {
    var bpm: Int
    var isFreeTempo: Bool
}

struct TimeSignature: Codable, Equatable, Sendable {
    var numerator: Int
    var denominator: Int
}

struct TrackConfig: Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var channel: Int
    var kind: TrackKind
    var preset: PresetRef
}

struct PresetRef: Codable, Equatable, Sendable {
    var fontId: String
    var bank: Int
    var program: Int
    var name: String
}

enum TrackKind: String, Codable, Equatable, Sendable {
    case instrument
}

enum RecordingStartMode: String, Codable, Equatable, Sendable {
    case immediate, firstNote
}

enum LiveScoreMode: String, Codable, Equatable, Sendable {
    case off, mini, full
}
