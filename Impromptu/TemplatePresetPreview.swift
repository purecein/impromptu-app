import Combine
import Foundation
import Observation

@MainActor
@Observable
final class TemplatePresetPreview {
    private struct Selection: Equatable {
        let editor: UUID
        let preset: PresetRef
    }

    let fonts: SoundFontManager
    @ObservationIgnored private weak var store: RecordingStore?
    @ObservationIgnored private var sessionSubscription: AnyCancellable?
    @ObservationIgnored private let load: (ResolvedSoundFontPreset) -> SoundFontPresetLoad

    private var canonical: ResolvedSoundFontPreset?
    private var canonicalLoad: SoundFontPresetLoad?
    private var audition: Selection?
    private var auditionLoad: SoundFontPresetLoad?
    @ObservationIgnored private var request: (selection: Selection, resolved: ResolvedSoundFontPreset)?
    @ObservationIgnored private var savingEditor = false
    @ObservationIgnored private var needsSavedPresetRefresh = false
    @ObservationIgnored private var needsAuditionRestore = false

    init(fonts: SoundFontManager, load: @escaping (ResolvedSoundFontPreset) -> SoundFontPresetLoad) {
        self.fonts = fonts
        self.load = load
    }

    func attach(to store: RecordingStore) {
        self.store = store
        sessionSubscription = store.$activeRecordingID.removeDuplicates().dropFirst().sink { [weak self] id in
            self?.sessionChanged(id: id)
        }
    }

    var isSessionActive: Bool { store?.session.state != .idle }

    func select(_ preset: PresetRef, editor: UUID) {
        guard let store, !isSessionActive else { return }
        request = (Selection(editor: editor, preset: preset), fonts.resolve(preset))
        defer { request = nil }
        // The store only invokes the loader after acquiring and releasing its idle input gate.
        // The request expires here even if the store deferred its canonical refresh.
        store.refreshLivePreset()
    }

    func close(editor: UUID) {
        guard audition?.editor == editor else { return }
        store?.refreshLivePreset()
    }

    func result(for preset: PresetRef, editor: UUID) -> SoundFontPresetLoad? {
        if audition == Selection(editor: editor, preset: preset) { return auditionLoad }
        return canonical?.requested == preset ? canonicalLoad : nil
    }

    func save<T>(_ action: () throws -> T) rethrows -> T {
        savingEditor = true
        defer {
            savingEditor = false
            if needsSavedPresetRefresh {
                needsSavedPresetRefresh = false
                store?.refreshLivePreset()
            }
        }
        return try action()
    }

    private func sessionChanged(id: UUID?) {
        guard let id, let store, audition != nil || needsAuditionRestore else { return }
        audition = nil
        auditionLoad = nil
        needsAuditionRestore = true
        let restore = RecordingMIDIInput.AuditionRestore(sessionID: id)
        RecordingMIDIInput.$auditionRestore.withValue(restore) {
            store.refreshLivePreset()
        }
        // If the normal target changed before the session reached main, keep its reload deferred.
        if restore.needsCanonicalRefresh {
            store.refreshLivePreset()
        }
    }

    func applyCanonical(_ selected: ResolvedSoundFontPreset) -> SoundFontPresetLoad {
        if savingEditor, let canonicalLoad {
            // The template update can run while armed. Ask the idle gate after the save publishes.
            needsSavedPresetRefresh = true
            return canonicalLoad
        }
        if let request {
            let base: SoundFontPresetLoad
            if canonical == selected, let canonicalLoad {
                base = canonicalLoad
            } else {
                base = load(selected)
                canonical = selected
                canonicalLoad = base
            }
            auditionLoad = load(request.resolved)
            audition = request.selection
            // Keep the template's resolved preset separate from the temporary audition.
            return base
        }

        let result: SoundFontPresetLoad
        if let audition, audition.preset == selected.requested, let auditionLoad,
           let applied = auditionLoad.applied, applied == selected {
            // Saving the current template can promote the already loaded audition.
            result = auditionLoad
        } else {
            result = load(selected)
        }
        canonical = selected
        canonicalLoad = result
        audition = nil
        auditionLoad = nil
        needsAuditionRestore = false
        return result
    }
}
