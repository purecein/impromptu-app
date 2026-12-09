import Foundation

struct ResolvedSoundFontPreset: Equatable, Sendable {
    enum Status: Equatable, Sendable { case normal, missingFile, loadFailed }

    let status: Status
    let fontID: String
    let fontName: String
    let path: URL?
    let preset: SoundFontPreset
    let requested: PresetRef

    var reference: PresetRef {
        PresetRef(fontId: fontID, bank: preset.bank, program: preset.program, name: preset.name)
    }
}

enum SoundFontPresetLoad: Equatable {
    case loaded(ResolvedSoundFontPreset)
    case failed(PresetRef)

    var applied: ResolvedSoundFontPreset? {
        if case .loaded(let preset) = self { return preset }
        return nil
    }

    var status: ResolvedSoundFontPreset.Status { applied?.status ?? .loadFailed }
}

extension SessionSummary {
    static func presetLine(for load: SoundFontPresetLoad?) -> String {
        guard case .failed(let requested) = load else { return presetLine(for: load?.applied) }
        // Reuse the localized warning prefix, since the DLS playback clause requires a successful load.
        let warning = String(localized: "studio.session.preset_load_failed \("")")
        let prefix = warning.components(separatedBy: " — ")[0]
        return "\(prefix) (\(requested.fontId) · \(requested.name))"
    }
}

enum SoundFontPresetResolver {
    static func resolve(
        _ requested: PresetRef, fonts: [StudioSoundFont], unreadableFiles: [URL] = []
    ) -> ResolvedSoundFontPreset {
        guard requested.fontId != StudioSoundFont.dlsID else { return dls(for: requested) }
        guard let font = fonts.first(where: { $0.id == requested.fontId }),
              let path = font.path, FileManager.default.fileExists(atPath: path.path) else {
            let unreadable = unreadableFiles.contains {
                $0.deletingPathExtension().lastPathComponent == requested.fontId
                    && FileManager.default.fileExists(atPath: $0.path)
            }
            return dls(for: requested, status: unreadable ? .loadFailed : .missingFile)
        }
        let preset = font.presets.first { $0.bank == requested.bank && $0.program == requested.program }
            ?? font.presets.min { ($0.bank, $0.program) < ($1.bank, $1.program) }
        guard let preset else { return dls(for: requested, status: .loadFailed) }
        return ResolvedSoundFontPreset(status: .normal, fontID: font.id, fontName: font.displayName,
                                       path: path, preset: preset, requested: requested)
    }

    static func dls(for requested: PresetRef, status: ResolvedSoundFontPreset.Status = .normal)
        -> ResolvedSoundFontPreset
    {
        let font = StudioSoundFont.dls
        let program = min(max(requested.program, 0), 127)
        return ResolvedSoundFontPreset(status: status, fontID: font.id, fontName: font.displayName,
                                       path: nil, preset: font.presets[program], requested: requested)
    }

    /// DLS uses the original program even when an SF2 substitute failed to load.
    static func load(
        _ selected: ResolvedSoundFontPreset,
        using loader: (ResolvedSoundFontPreset) throws -> Void,
        loadDLS: (ResolvedSoundFontPreset) throws -> Void
    ) -> SoundFontPresetLoad {
        var dls = selected
        if selected.path != nil {
            do {
                try loader(selected)
                return .loaded(selected)
            } catch {
                dls = Self.dls(for: selected.requested, status: .loadFailed)
            }
        }
        do {
            try loadDLS(dls)
            return .loaded(dls)
        } catch {
            return .failed(selected.requested)
        }
    }
}
