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

    let recordingStore: RecordingStore

    private var cancellables = Set<AnyCancellable>()

    init() {
        // SwiftUI creates AppServices on the main actor at app launch.
        let (templates, store) = MainActor.assumeIsolated { [settings, audioEngine] in
            let templates = TemplateManager()
            let store = RecordingStore(templateManager: templates, settings: settings,
                                       applyLivePreset: audioEngine.applyLivePreset,
                                       setMetronomeGrid: audioEngine.metronome.setGrid)
            return (templates, store)
        }
        templateManager = templates
        recordingStore = store
        midiPlayer.audioEngine = audioEngine
        settings.$metronomeVolume
            .sink { [metronome = audioEngine.metronome] in metronome.setVolume($0) }
            .store(in: &cancellables)

        // 다운로드 완료 → 사운드폰트 목록 재검색
        sfDownloader.onCompleted = { [weak self] _ in
            self?.audioEngine.refreshSoundFonts()
        }

        // 삭제 완료 → 파일 재생에 사용하는 사운드폰트 목록 재검색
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
