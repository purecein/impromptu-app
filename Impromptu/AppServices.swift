import Foundation
import Combine
import AppKit
import CoreMIDI

/// 앱 전역 서비스를 소유하고 MIDI → Audio/Recording 연결을 담당.
final class AppServices: ObservableObject {
    let midiManager  = MIDIManager()
    let audioEngine  = AudioEngine()
    let settings     = SettingsStore()
    let midiPlayer   = MIDIPlayer()
    let templateManager: TemplateManager
    let soundFontManager: SoundFontManager
    // Both editor entry points use the single app-owned live sampler.
    @MainActor private(set) static weak var editorPreview: TemplatePresetPreview?

    let recordingStore: RecordingStore

    private var cancellables = Set<AnyCancellable>()

    init() {
        // SwiftUI creates AppServices on the main actor at app launch.
        let (templates, soundFonts, store) = MainActor.assumeIsolated { [settings, audioEngine, midiManager] in
            let templates = TemplateManager()
            let soundFonts = SoundFontManager()
            var lastSamplerLoad: ResolvedSoundFontPreset?
            let preview = TemplatePresetPreview(fonts: soundFonts) { selected in
                let result = audioEngine.applyLivePreset(selected)
                lastSamplerLoad = result.applied
                return result
            }
            let store = RecordingStore(templateManager: templates, settings: settings,
                                       midiSources: midiManager.sourceUpdates,
                                       resolvePreset: soundFonts.resolve,
                                       applyLivePreset: preview.applyCanonical,
                                       setMetronomeGrid: audioEngine.metronome.setGrid,
                                       liveScoreWindow: ScoreWindowManager.shared)
            preview.attach(to: store)
            Self.editorPreview = preview
            // The output restart keeps the attached sampler. Let an armed or active take keep its preset.
            audioEngine.onOutputDeviceRestart = { [weak store] in store?.refreshLivePreset() }
            audioEngine.onSoundFontSettingsAppeared = { [weak soundFonts] in soundFonts?.rescan() }
            soundFonts.onScanCompleted = { [weak store] in
                guard let store else { return }
                Self.refreshPresetAfterSoundFontScan(store: store, lastSamplerLoad: lastSamplerLoad)
            }
            soundFonts.rescan()
            return (templates, soundFonts, store)
        }
        templateManager = templates
        soundFontManager = soundFonts
        recordingStore = store
        midiPlayer.audioEngine = audioEngine
        midiPlayer.soundFontManager = soundFonts
        settings.$metronomeVolume
            .sink { [metronome = audioEngine.metronome] in metronome.setVolume($0) }
            .store(in: &cancellables)

        let receive: (MIDIEndpointRef, MIDIManager.PacketEvents) -> Void = { [weak store, audioEngine] endpoint, events in
            store?.receiveMIDI(from: endpoint, events: events, play: audioEngine.handle)
        }
        MainActor.assumeIsolated { midiManager.startReceiving(onPacket: receive) }

        // 앱 종료 전에 정지가 확정된 자동 저장 테이크를 저장한다.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object:  nil,
            queue:   .main
        ) { [weak store, weak audioEngine] _ in
            MainActor.assumeIsolated {
                store?.prepareForTermination()
                audioEngine?.metronome.stop()
            }
        }

        // 자식 objectWillChange → AppServices로 전파 (MenuBarExtra label 갱신 등)
        [midiManager.objectWillChange.eraseToAnyPublisher(),
         audioEngine.objectWillChange.eraseToAnyPublisher(),
         settings.objectWillChange.eraseToAnyPublisher(),
         midiPlayer.objectWillChange.eraseToAnyPublisher()
        ].forEach { pub in
            pub.sink { [weak self] _ in self?.objectWillChange.send() }
               .store(in: &cancellables)
        }
        // Forward recording changes to the MenuBarExtra label.
        recordingStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    @MainActor
    static func refreshPresetAfterSoundFontScan(store: RecordingStore, lastSamplerLoad: ResolvedSoundFontPreset?) {
        // The store publishes the canonical preset while the sampler plays an editor audition.
        if let lastSamplerLoad, lastSamplerLoad != store.livePreset?.applied {
            guard let path = lastSamplerLoad.path, !FileManager.default.fileExists(atPath: path.path) else { return }
        } else if store.currentTemplate.tracks.first?.preset.fontId == StudioSoundFont.dlsID {
            return
        }
        store.refreshLivePreset()
    }
}
