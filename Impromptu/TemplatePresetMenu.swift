import Foundation

enum TemplatePresetMenu: Equatable {
    struct Entry: Equatable {
        let reference: PresetRef
        var number: String { "\(reference.bank):\(reference.program)" }
    }

    struct Category: Equatable {
        let name: String
        let entries: [Entry]
    }

    struct Bank: Equatable {
        let number: Int
        let entries: [Entry]
    }

    case single(Entry)
    case gm(categories: [Category], additionalBanks: [Bank])
    case banks([Bank])

    static func make(for font: StudioSoundFont) -> Self {
        let entries = sortedEntries(for: font)
        if entries.count == 1, let first = entries.first { return .single(first) }

        let grouped = Dictionary(grouping: entries, by: \.reference.bank)
        let banks = grouped.keys.sorted().map { Bank(number: $0, entries: grouped[$0, default: []]) }
        let zero = grouped[0, default: []]
        let programs = Dictionary(grouping: zero, by: \.reference.program)
        guard InstrumentList.all.allSatisfy({ programs[$0.id] != nil }) else { return .banks(banks) }

        let categories = InstrumentList.categories.map { category in
            Category(name: category, entries: InstrumentList.instruments(in: category).flatMap {
                programs[$0.id, default: []]
            })
        }
        return .gm(categories: categories, additionalBanks: banks.filter { $0.number != 0 })
    }

    static func firstPreset(in font: StudioSoundFont) -> PresetRef? {
        // The scan excludes negative indices, so 0:0 sorts first whenever present.
        sortedEntries(for: font).first?.reference
    }

    static func warning(resolution: ResolvedSoundFontPreset.Status, preview: SoundFontPresetLoad?) -> Warning? {
        if resolution == .missingFile { return .missingFile }
        if resolution == .loadFailed || preview?.status == .loadFailed { return .loadFailed }
        return nil
    }

    enum Warning: Equatable {
        case missingFile, loadFailed
    }

    private static func sortedEntries(for font: StudioSoundFont) -> [Entry] {
        font.presets
            .filter { (0..<128).contains($0.bank) && (0..<128).contains($0.program) }
            .sorted { ($0.bank, $0.program) < ($1.bank, $1.program) }
            .map {
                Entry(reference: PresetRef(fontId: font.id, bank: $0.bank, program: $0.program, name: $0.name))
            }
    }
}
