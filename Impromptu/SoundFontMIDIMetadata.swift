import Foundation

enum SoundFontMIDIMetadata {
    static func encode(_ preset: PresetRef) -> String {
        let name = preset.name.replacingOccurrences(of: "|", with: "/")
        return "SF2:bank=\(preset.bank)|program=\(preset.program)|name=\(name)|id=\(preset.fontId)"
    }

    static func decode(_ text: String) -> PresetRef? {
        // maxSplits preserves every separator in the final id field.
        let fields = text.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0].hasPrefix("SF2:bank="),
              fields[1].hasPrefix("program="), fields[2].hasPrefix("name="), fields[3].hasPrefix("id="),
              let bank = Int(fields[0].dropFirst("SF2:bank=".count)), (0..<128).contains(bank),
              let program = Int(fields[1].dropFirst("program=".count)), (0..<128).contains(program)
        else { return nil }
        let id = fields[3].dropFirst("id=".count)
        guard !id.isEmpty else { return nil }
        return PresetRef(fontId: String(id), bank: bank, program: program,
                         name: String(fields[2].dropFirst("name=".count)))
    }

    static func playbackReference(soundFontTag: String, instrumentName: String) -> PresetRef {
        if let reference = decode(soundFontTag) { return reference }
        let program = InstrumentList.all.first { $0.name == instrumentName }?.id ?? 0
        return SoundFontPresetResolver.dls(for: PresetRef(
            fontId: StudioSoundFont.dlsID, bank: 0, program: program, name: instrumentName
        )).reference
    }
}
