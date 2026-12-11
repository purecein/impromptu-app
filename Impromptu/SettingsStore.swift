import Foundation
import Combine

/// 앱 전역 설정 — UserDefaults 영구 저장.
final class SettingsStore: ObservableObject {

    // MARK: - MIDI

    private var legacyDisabledSources: Set<String> = []
    @Published private var portEnabledOverrides: [String: Bool] = [:]
    let midiRoutingDidChange = PassthroughSubject<Void, Never>()

    /// 레코딩 시작/종료 시 효과음 재생 여부 (기본값: 켜짐)
    @Published var playRecordingSound: Bool = true

    // MARK: - Save

    /// BPM 다이얼로그 기본값 + 자동 저장 시 사용되는 BPM (20–300)
    @Published var defaultBPM: Int = 120

    private var legacyDeviceTriggers: [String: DeviceTriggers] = [:]
    @Published private var portDeviceTriggers: [String: DeviceTriggers] = [:]

    /// MIDI Learn 진행 중인 대상 (nil = 미진행)
    @Published private(set) var learningTarget: LearningTarget? = nil

    /// 편의 프로퍼티 — 하나라도 Learn 중이면 true
    var isLearning: Bool { learningTarget != nil }

    // MARK: - Audio

    /// 선택된 출력 장치 UID ("" = 시스템 기본값)
    @Published var outputDeviceUID: String = ""
    @Published private(set) var metronomeVolume: Double = 0.7

    // MARK: - Save mode / path

    @Published var saveMode: SaveMode = .dialog
    @Published var saveDirectory: URL = MIDIFileWriter.savesDirectory()

    // MARK: - Nested types

    enum SaveMode: String, CaseIterable, Equatable {
        case dialog = "dialog"
        case auto   = "auto"

        var displayName: String {
            switch self {
            case .dialog: return String(localized: "settings.save.mode.dialog")
            case .auto:   return String(localized: "settings.save.mode.auto")
            }
        }
    }

    /// CC 또는 Note 기반 트리거 이벤트
    struct TriggerEvent: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case note, cc }
        let kind:   Kind
        let number: UInt8

        var displayName: String {
            switch kind {
            case .note: return String(localized: "trigger.event.note \(Int(number)) \(Self.noteName(number))")
            case .cc:   return String(localized: "trigger.event.cc \(Int(number))")
            }
        }

        private static func noteName(_ note: UInt8) -> String {
            let names = ["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
            return "\(names[Int(note) % 12])\(Int(note) / 12 - 1)"
        }
    }

    /// 장치 하나의 트리거와 노브 매핑
    struct DeviceTriggers: Codable, Equatable {
        var start: TriggerEvent? = nil
        var stop:  TriggerEvent? = nil
        var bpmKnobCC: UInt8? = nil
    }

    /// MIDI Learn 대상 (장치 + 역할)
    struct LearningTarget: Equatable, Sendable {
        enum Role: Equatable, Sendable { case start, stop, bpmKnob }
        let id = UUID()
        let sourceName: String
        let role:       Role
    }

    // MARK: - UserDefaults keys

    private enum Keys {
        static let disabledSources    = "settings.disabledSources"
        static let deviceTriggers     = "settings.deviceTriggers"
        static let portEnabledOverrides = "settings.portEnabledOverrides"
        static let portDeviceTriggers   = "settings.portDeviceTriggers"
        static let outputDeviceUID    = "settings.outputDeviceUID"
        static let metronomeVolume    = "settings.metronomeVolume"
        static let saveMode           = "settings.saveMode"
        static let saveDirectory      = "settings.saveDirectory"
        static let playRecordingSound = "settings.playRecordingSound"
        static let defaultBPM         = "settings.defaultBPM"
        /// 구 단일 트리거 키 — 마이그레이션 후 제거
        static let legacyTrigger      = "settings.triggerEvent"
    }

    // MARK: - Init

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    // MARK: - Port settings

    func isSourceEnabled(_ source: String) -> Bool {
        portEnabledOverrides[source] ?? !legacyDisabledSources.contains(MIDIManager.normalizedName(source))
    }

    @MainActor
    func setSourceEnabled(_ enabled: Bool, for source: String) {
        portEnabledOverrides[source] = enabled
        midiRoutingDidChange.send()
        persist()
    }

    func triggers(for source: String) -> DeviceTriggers? {
        let mapping = portDeviceTriggers[source] ?? legacyDeviceTriggers[MIDIManager.normalizedName(source)]
        return mapping == DeviceTriggers() ? nil : mapping
    }

    @MainActor
    func resolvedMIDIRouting(for connectedSources: [String]) -> (
        disabledSources: Set<String>, triggers: [String: DeviceTriggers]
    ) {
        let sources = Set(connectedSources).union(portEnabledOverrides.keys).union(portDeviceTriggers.keys)
        var disabledSources: Set<String> = []
        var triggers: [String: DeviceTriggers] = [:]
        for source in sources {
            if !isSourceEnabled(source) { disabledSources.insert(source) }
            triggers[source] = self.triggers(for: source)
        }
        return (disabledSources, triggers)
    }

    // MARK: - MIDI Learn API

    func isLearning(source: String, role: LearningTarget.Role) -> Bool {
        learningTarget?.sourceName == source && learningTarget?.role == role
    }

    @MainActor
    func startLearning(source: String, role: LearningTarget.Role) {
        learningTarget = LearningTarget(sourceName: source, role: role)
        midiRoutingDidChange.send()
    }

    @MainActor
    func cancelLearning() {
        guard learningTarget != nil else { return }
        learningTarget = nil
        midiRoutingDidChange.send()
    }

    /// Apply only to the request that was active when the callback classified the input.
    @MainActor
    func learnTrigger(_ trigger: TriggerEvent?, for target: LearningTarget) {
        guard learningTarget?.id == target.id else { return }
        guard let trigger else {
            cancelLearning()
            return
        }
        let source = target.sourceName
        var triggers = self.triggers(for: source) ?? DeviceTriggers()
        switch target.role {
        case .start: triggers.start = trigger
        case .stop:  triggers.stop  = trigger
        case .bpmKnob:
            guard trigger.kind == .cc else { return }
            triggers.bpmKnobCC = trigger.number
        }
        portDeviceTriggers[source] = triggers
        learningTarget = nil
        midiRoutingDidChange.send()
        persist()
    }

    @MainActor
    func clearTrigger(source: String, role: LearningTarget.Role) {
        var triggers = self.triggers(for: source) ?? DeviceTriggers()
        switch role {
        case .start: triggers.start = nil
        case .stop:  triggers.stop  = nil
        case .bpmKnob: triggers.bpmKnobCC = nil
        }
        // An empty mapping is an explicit override that suppresses the inherited mapping.
        portDeviceTriggers[source] = triggers
        midiRoutingDidChange.send()
        persist()
    }

    // MARK: - Persistence

    func setMetronomeVolume(_ volume: Double) {
        guard volume.isFinite else { return }
        let clamped = min(max(volume, 0), 1)
        guard clamped != metronomeVolume else { return }
        metronomeVolume = clamped
        defaults.set(clamped, forKey: Keys.metronomeVolume)
    }

    func persist() {
        if let data = try? JSONEncoder().encode(portEnabledOverrides) {
            defaults.set(data, forKey: Keys.portEnabledOverrides)
        }
        if let data = try? JSONEncoder().encode(portDeviceTriggers) {
            defaults.set(data, forKey: Keys.portDeviceTriggers)
        }
        defaults.set(outputDeviceUID,    forKey: Keys.outputDeviceUID)
        defaults.set(saveMode.rawValue,  forKey: Keys.saveMode)
        defaults.set(saveDirectory.path, forKey: Keys.saveDirectory)
        defaults.set(playRecordingSound, forKey: Keys.playRecordingSound)
        defaults.set(defaultBPM,         forKey: Keys.defaultBPM)
    }

    private func load() {
        if let data = defaults.data(forKey: Keys.disabledSources),
           let arr  = try? JSONDecoder().decode([String].self, from: data) {
            legacyDisabledSources = Set(arr)
        }

        // 신규 장치별 트리거
        if let data = defaults.data(forKey: Keys.deviceTriggers),
           let dict = try? JSONDecoder().decode([String: DeviceTriggers].self, from: data) {
            legacyDeviceTriggers = dict
        }

        if let data = defaults.data(forKey: Keys.portEnabledOverrides),
           let overrides = try? JSONDecoder().decode([String: Bool].self, from: data) {
            portEnabledOverrides = overrides
        }
        if let data = defaults.data(forKey: Keys.portDeviceTriggers),
           let overrides = try? JSONDecoder().decode([String: DeviceTriggers].self, from: data) {
            portDeviceTriggers = overrides
        }

        // 구 단일 트리거 마이그레이션 — 장치 매핑 불가이므로 조용히 삭제
        if legacyDeviceTriggers.isEmpty,
           defaults.object(forKey: Keys.legacyTrigger) != nil {
            defaults.removeObject(forKey: Keys.legacyTrigger)
        }

        outputDeviceUID = defaults.string(forKey: Keys.outputDeviceUID) ?? ""
        if let volume = defaults.object(forKey: Keys.metronomeVolume) as? Double, volume.isFinite {
            metronomeVolume = min(max(volume, 0), 1)
        }
        if let raw  = defaults.string(forKey: Keys.saveMode),
           let mode = SaveMode(rawValue: raw) { saveMode = mode }
        if let path = defaults.string(forKey: Keys.saveDirectory) {
            saveDirectory = URL(fileURLWithPath: path)
        }
        // 저장된 값이 있으면 사용, 없으면 기본값(true) 유지
        if defaults.object(forKey: Keys.playRecordingSound) != nil {
            playRecordingSound = defaults.bool(forKey: Keys.playRecordingSound)
        }
        if defaults.object(forKey: Keys.defaultBPM) != nil {
            let saved = defaults.integer(forKey: Keys.defaultBPM)
            defaultBPM = max(20, min(300, saved))
        }
    }
}
