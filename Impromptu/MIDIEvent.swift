import Foundation

enum MIDIEvent {
    case noteOn(channel: UInt8, note: UInt8, velocity: UInt8)
    case noteOff(channel: UInt8, note: UInt8)
    case controlChange(channel: UInt8, controller: UInt8, value: UInt8)
    case pitchBend(channel: UInt8, value: UInt16)
    case aftertouch(channel: UInt8, pressure: UInt8)
    case programChange(channel: UInt8, program: UInt8)
}

extension MIDIEvent {
    private static let noteOnFormat = String(localized: "studio.debug.note_on")
    private static let noteOffFormat = String(localized: "studio.debug.note_off")
    private static let controlChangeFormat = String(localized: "studio.debug.control_change")
    private static let pitchBendFormat = String(localized: "studio.debug.pitch_bend")
    private static let aftertouchFormat = String(localized: "studio.debug.aftertouch")
    private static let programChangeFormat = String(localized: "studio.debug.program_change")

    var debugDescription: String {
        switch self {
        case .noteOn(_, let note, let velocity):
            return String(format: Self.noteOnFormat, midiNoteName(note), Int(velocity))
        case .noteOff(_, let note):
            return String(format: Self.noteOffFormat, midiNoteName(note))
        case .controlChange(_, let cc, let value):
            return String(format: Self.controlChangeFormat, Int(cc), Int(value))
        case .pitchBend(_, let value):
            return String(format: Self.pitchBendFormat, Int(value) - 8192)
        case .aftertouch(_, let pressure):
            return String(format: Self.aftertouchFormat, Int(pressure))
        case .programChange(_, let prog):
            return String(format: Self.programChangeFormat, Int(prog))
        }
    }
}

private func midiNoteName(_ note: UInt8) -> String {
    let names = ["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
    let octave = Int(note) / 12 - 1
    return "\(names[Int(note) % 12])\(octave)"
}
