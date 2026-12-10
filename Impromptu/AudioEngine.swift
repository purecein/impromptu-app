import AVFoundation
import AudioToolbox
import CoreAudio

// MARK: - AudioOutputDevice

struct AudioOutputDevice: Identifiable, Equatable {
    let id: String        // uid — stable across launches (Identifiable)
    let deviceID: AudioDeviceID
    let name: String
    var uid: String { id }
}

// MARK: - AudioEngine

final class AudioEngine: ObservableObject {

    // Soundfont
    // Output device
    @Published private(set) var outputDevices: [AudioOutputDevice] = []

    private let engine          = AVAudioEngine()
    private let sampler         = AVAudioUnitSampler()  // 실시간 MIDI 입력 전용
    private let playbackSampler = AVAudioUnitSampler()  // MIDI 파일 재생 전용
    let metronome: Metronome
    var onOutputDeviceRestart: (() -> Void)?
    var onSoundFontSettingsAppeared: (() -> Void)?

    // MARK: - UserDefaults keys

    private enum Keys {
        static let outputDeviceUID = "impromptu.outputDeviceUID"
    }

    // MARK: - init

    init() {
        metronome = Metronome(engine: engine)
        engine.attach(sampler)
        engine.connect(sampler, to: engine.mainMixerNode, format: nil)
        // 재생 전용 샘플러: 메인 믹서에 연결하되 @Published 상태와 무관하게 동작
        engine.attach(playbackSampler)
        engine.connect(playbackSampler, to: engine.mainMixerNode, format: nil)
        do { try engine.start() } catch { print("[AudioEngine] start: \(error)") }

        outputDevices       = discoverOutputDevices()
        restoreOutputDevice()
    }

    // MARK: - Public soundfont API

    /// Loads the live sampler on the main actor, outside the recording input lock.
    @MainActor
    func applyLivePreset(_ selected: ResolvedSoundFontPreset) -> SoundFontPresetLoad {
        Self.loadPreset(selected, on: sampler)
    }

    private static func loadPreset(
        _ selected: ResolvedSoundFontPreset, on sampler: AVAudioUnitSampler
    ) -> SoundFontPresetLoad {
        SoundFontPresetResolver.load(selected) { preset in
            if let url = preset.path {
                try sampler.loadSoundBankInstrument(at: url, program: UInt8(preset.preset.program),
                                                    bankMSB: 0x79, bankLSB: UInt8(preset.preset.bank))
            }
        } loadDLS: { preset in
            do {
                try sampler.loadSoundBankInstrument(at: systemDLSURL, program: UInt8(preset.preset.program),
                                                    bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                                                    bankLSB: UInt8(kAUSampler_DefaultBankLSB))
            } catch {
                print("[AudioEngine] DLS load failed: \(error)")
                throw error
            }
        }
    }

    /// macOS 내장 GM DLS 파일 경로 (CoreAudio 번들 내 고정 위치).
    private static let systemDLSURL = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    // MARK: - Output device discovery

    private func discoverOutputDevices() -> [AudioOutputDevice] {
        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &size
        ) == noErr else { return [] }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &size, &deviceIDs
        )

        var result: [AudioOutputDevice] = []
        for devID in deviceIDs {
            guard hasOutputStreams(devID) else { continue }
            let name = deviceString(devID, kAudioDevicePropertyDeviceNameCFString)
            let uid  = deviceString(devID, kAudioDevicePropertyDeviceUID)
            guard !uid.isEmpty else { continue }
            result.append(AudioOutputDevice(id: uid, deviceID: devID, name: name))
        }
        return result
    }

    private func hasOutputStreams(_ devID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope:    kAudioDevicePropertyScopeOutput,
            mElement:  kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(devID, &addr, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return false }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(devID, &addr, 0, nil, &size, raw) == noErr else { return false }
        return raw.load(as: AudioBufferList.self).mNumberBuffers > 0
    }

    private func deviceString(_ devID: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain
        )
        var cfStr: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        AudioObjectGetPropertyData(devID, &addr, 0, nil, &size, &cfStr)
        return cfStr as String
    }

    // MARK: - Output device selection

    private func restoreOutputDevice() {
        let saved = UserDefaults.standard.string(forKey: Keys.outputDeviceUID) ?? ""
        guard !saved.isEmpty,
              outputDevices.contains(where: { $0.uid == saved }) else { return }
        setOutputDevice(uid: saved)
    }

    func setOutputDevice(uid: String) {
        guard let device = outputDevices.first(where: { $0.uid == uid }) else { return }
        metronome.suspend()
        defer { metronome.resume() }
        engine.stop()
        do {
            try engine.outputNode.auAudioUnit.setDeviceID(device.deviceID)
            try engine.start()
            onOutputDeviceRestart?()
            UserDefaults.standard.set(uid, forKey: Keys.outputDeviceUID)
        } catch {
            print("[AudioEngine] setOutputDevice failed: \(error)")
            try? engine.start()
        }
    }

    func resetOutputDevice() {
        // Revert to system default
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain
        )
        var defaultID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &defaultID)

        metronome.suspend()
        defer { metronome.resume() }
        engine.stop()
        do {
            try engine.outputNode.auAudioUnit.setDeviceID(defaultID)
            try engine.start()
            onOutputDeviceRestart?()
            UserDefaults.standard.removeObject(forKey: Keys.outputDeviceUID)
        } catch {
            print("[AudioEngine] resetOutputDevice failed: \(error)")
            try? engine.start()
        }
    }

    // MARK: - Playback sampler API (스튜디오 @Published 상태 변경 없음)

    /// Loads the dedicated playback sampler without publishing studio state.
    @MainActor
    func preparePlayback(_ selected: ResolvedSoundFontPreset) -> ResolvedSoundFontPreset? {
        let applied = Self.loadPreset(selected, on: playbackSampler).applied
        playbackSampler.volume = applied == nil ? 0 : 1
        return applied
    }

    /// 재생 전용 샘플러에 MIDI 이벤트를 전달한다. (백그라운드 스레드 안전)
    func handlePlayback(_ event: MIDIEvent) {
        switch event {
        case .noteOn(let ch, let note, let vel):
            playbackSampler.startNote(note, withVelocity: vel, onChannel: ch)
        case .noteOff(let ch, let note):
            playbackSampler.stopNote(note, onChannel: ch)
        case .controlChange(let ch, let cc, let val):
            playbackSampler.sendController(cc, withValue: val, onChannel: ch)
        case .pitchBend(let ch, let val):
            playbackSampler.sendPitchBend(val, onChannel: ch)
        case .aftertouch(let ch, let pressure):
            playbackSampler.sendPressure(pressure, onChannel: ch)
        case .programChange(let ch, let prog):
            playbackSampler.sendProgramChange(prog, onChannel: ch)
        }
    }

    /// 재생 전용 샘플러의 모든 채널에 All Notes Off를 전송한다.
    /// 재생 완료 또는 중단 시 호출.
    func stopPlayback() {
        for ch: UInt8 in 0..<16 {
            playbackSampler.sendController(123, withValue: 0, onChannel: ch)
        }
    }

    // MARK: - MIDI event handling (thread-safe)

    func handle(_ event: MIDIEvent) {
        switch event {
        case .noteOn(let ch, let note, let vel):
            sampler.startNote(note, withVelocity: vel, onChannel: ch)
        case .noteOff(let ch, let note):
            sampler.stopNote(note, onChannel: ch)
        case .controlChange(let ch, let cc, let val):
            sampler.sendController(cc, withValue: val, onChannel: ch)
        case .pitchBend(let ch, let val):
            sampler.sendPitchBend(val, onChannel: ch)
        case .aftertouch(let ch, let pressure):
            sampler.sendPressure(pressure, onChannel: ch)
        case .programChange(let ch, let prog):
            sampler.sendProgramChange(prog, onChannel: ch)
        }
    }

    deinit { engine.stop() }
}
