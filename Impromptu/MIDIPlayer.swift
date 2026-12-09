import Foundation

/// .mid 파일을 비동기로 재생. 메인 스레드 전용 (stop/play 호출 포함).
///
/// 재생은 AudioEngine의 playbackSampler(전용 샘플러)를 통해 이루어지며,
/// 스튜디오의 현재 사운드폰트/악기 선택 상태(@Published)는 전혀 변경하지 않는다.
final class MIDIPlayer: ObservableObject {
    @Published private(set) var playingItemID: UUID?

    var audioEngine: AudioEngine?
    var soundFontManager: SoundFontManager?

    private let eventLock = NSLock()
    private var playTask: Task<Void, Never>?

    // MARK: - Playback

    /// url을 파싱해 itemID 태그로 재생 시작.
    /// 파일 내 메타 이벤트(0x04 악기명, 0x01 사운드폰트 태그)를 읽어
    /// 재생 전용 샘플러에 해당 사운드폰트/악기를 로드한 뒤 재생한다.
    /// 스튜디오의 selectedSoundFont / currentProgram 등 상태는 변경하지 않는다.
    func play(url: URL, itemID: UUID) {
        stop()
        playingItemID = itemID
        let engine = audioEngine
        let soundFonts = soundFontManager

        playTask = Task { [weak self, eventLock] in
            let playerRef = self

            guard let result = try? MIDIFileReader.parse(url: url) else {
                await MainActor.run {
                    if !Task.isCancelled { playerRef?.playingItemID = nil }
                }
                return
            }

            await soundFonts?.waitForScan()
            let requested = SoundFontMIDIMetadata.playbackReference(
                soundFontTag: result.soundFontTag, instrumentName: result.instrumentName
            )
            let applied = await MainActor.run { () -> ResolvedSoundFontPreset? in
                guard !Task.isCancelled else { return nil }
                let selection = soundFonts?.resolve(requested)
                    ?? SoundFontPresetResolver.resolve(requested, fonts: [])
                return engine?.preparePlayback(selection)
            }

            let startNs = DispatchTime.now().uptimeNanoseconds
            for (index, event) in result.scheduledEvents.enumerated() {
                guard !Task.isCancelled else { break }

                let targetNs = startNs &+ event.timeNanoseconds
                let now = DispatchTime.now().uptimeNanoseconds
                if targetNs > now {
                    try? await Task.sleep(nanoseconds: targetNs - now)
                }
                guard !Task.isCancelled else { break }

                // The leading PC is the DAW hint. The loaded SF2 already has the resolved bank/program.
                if let applied, applied.path != nil, index == 0, event.timeNanoseconds == 0,
                   case .programChange(_, let program) = event.event, Int(program) == requested.program {
                    continue
                }
                eventLock.withLock {
                    if !Task.isCancelled { engine?.handlePlayback(event.event) }
                }
            }

            // 재생 완료 / 중단 후: 모든 음 정지
            await MainActor.run {
                if !Task.isCancelled {
                    engine?.stopPlayback()
                    playerRef?.playingItemID = nil
                }
            }
        }
    }

    /// 재생 중단 (메인 스레드 전용).
    func stop() {
        playTask?.cancel()
        playTask = nil
        playingItemID = nil
        eventLock.withLock { audioEngine?.stopPlayback() }
    }

    func isPlaying(_ itemID: UUID) -> Bool {
        playingItemID == itemID
    }
}
