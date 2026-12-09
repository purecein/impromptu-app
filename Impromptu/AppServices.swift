import Foundation
import Combine
import AppKit

/// 앱 전역 서비스를 소유하고 MIDI → Audio/Recording 연결을 담당.
final class AppServices: ObservableObject {
    let midiManager  = MIDIManager()
    let audioEngine  = AudioEngine()
    let settings     = SettingsStore()
    let midiPlayer   = MIDIPlayer()
    let sfDownloader = SoundFontDownloadManager()
    let templateManager: TemplateManager
    let soundFontManager: SoundFontManager

    let recordingStore: RecordingStore

    private var cancellables = Set<AnyCancellable>()

    init() {
        // SwiftUI creates AppServices on the main actor at app launch.
        let (templates, soundFonts, store) = MainActor.assumeIsolated { [settings, audioEngine] in
            let templates = TemplateManager()
            let soundFonts = SoundFontManager()
            let store = RecordingStore(templateManager: templates, settings: settings,
                                       resolvePreset: soundFonts.resolve,
                                       applyLivePreset: audioEngine.applyLivePreset,
                                       setMetronomeGrid: audioEngine.metronome.setGrid)
            // The output restart keeps the attached sampler. Let an armed or active take keep its preset.
            audioEngine.onOutputDeviceRestart = { [weak store] in store?.refreshLivePreset() }
            audioEngine.onSoundFontSettingsAppeared = { [weak soundFonts] in soundFonts?.rescan() }
            soundFonts.onScanCompleted = { [weak store] in
                guard let store, let requested = store.currentTemplate.tracks.first?.preset,
                      requested.fontId != StudioSoundFont.dlsID else { return }
                store.refreshLivePreset()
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

        // 다운로드 완료 → 사운드폰트 목록 재검색
        sfDownloader.onCompleted = { [weak self] _ in
            self?.audioEngine.refreshSoundFonts()
        }

        // 삭제 완료 → v1 목록 재검색 (Phase 10 제거 대상)
        sfDownloader.onDeleted = { [weak self] _ in
            self?.audioEngine.refreshSoundFonts()
        }

        midiManager.onMIDIEvent = { [weak store, audioEngine] event, hostTime, sourceName in
            store?.receiveMIDI(event, hostTime: hostTime, source: sourceName, play: audioEngine.handle)
        }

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
         midiPlayer.objectWillChange.eraseToAnyPublisher(),
         sfDownloader.objectWillChange.eraseToAnyPublisher()
        ].forEach { pub in
            pub.sink { [weak self] _ in self?.objectWillChange.send() }
               .store(in: &cancellables)
        }
        // Forward recording changes to the MenuBarExtra label.
        recordingStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }
}
