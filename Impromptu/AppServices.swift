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
        let (templates, store) = MainActor.assumeIsolated { [settings] in
            let templates = TemplateManager()
            let store = RecordingStore(templateManager: templates, settings: settings)
            return (templates, store)
        }
        templateManager = templates
        recordingStore = store
        midiPlayer.audioEngine = audioEngine

        // 다운로드 완료 → 사운드폰트 목록 재검색
        sfDownloader.onCompleted = { [weak self] _ in
            self?.audioEngine.refreshSoundFonts()
        }

        // 삭제 완료 → 현재 선택 중이었으면 DLS로 전환 후 목록 재검색
        sfDownloader.onDeleted = { [weak self] entry in
            guard let self else { return }
            if self.audioEngine.selectedSoundFont?.id == entry.id {
                self.audioEngine.selectDLS()
            }
            self.audioEngine.refreshSoundFonts()
        }

        audioEngine.$currentProgram.combineLatest(audioEngine.$isFallbackMode, audioEngine.$selectedSoundFont)
            .sink { [weak store] program, isFallbackMode, soundFont in
                store?.updateInstrumentState(program: program, isFallbackMode: isFallbackMode, soundFontName: soundFont?.displayName)
            }
            .store(in: &cancellables)
        midiManager.onMIDIEvent = { [weak store, audioEngine] event, hostTime, sourceName in
            store?.receiveMIDI(event, hostTime: hostTime, source: sourceName, play: audioEngine.handle)
        }

        // 앱 종료 전에 정지가 확정된 자동 저장 테이크를 저장한다.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object:  nil,
            queue:   .main
        ) { [weak store] _ in
            MainActor.assumeIsolated { store?.prepareForTermination() }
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
