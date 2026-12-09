import Foundation
import AppKit
import Combine

/// 레코딩 상태 관리 + 저장된/미저장 항목 목록을 담당.
/// MIDI 입력은 락으로 보호된 캡처에 기록하고, 완료된 전환을 메인 큐에서 반영한다.
@MainActor
final class RecordingStore: ObservableObject {
    @Published private(set) var items: [RecordingItem] = []
    /// Shared by the armed and recording states so a displayed Stop stays bound to one session.
    @Published private(set) var activeRecordingID: UUID?
    @Published var showBPMSheet = false
    @Published private(set) var currentTemplate: Template

    private(set) var pendingSaveItemID: UUID?
    var onStudioPresentationRequested: (() -> Void)?
    var currentTemplateID: UUID { currentTemplate.id }
    let session: RecordingSession

    private weak var settings:    SettingsStore?
    private let templateManager: TemplateManager
    private let directoryOverride: URL?
    private let saveModeOverride: SettingsStore.SaveMode?
    private var unsavedBPM: [UUID: Int] = [:]
    private let input: RecordingMIDIInput
    private let applyLivePreset: (PresetRef) -> Void
    private let setMetronomeGrid: (MetronomeGrid?) -> Void
    private var templateSubscription: AnyCancellable?
    private var routingSubscription: AnyCancellable?
    private var isShuttingDown = false
    var isRecording: Bool { session.state == .recording }

    /// 재시도할 때도 해당 녹음의 세션 BPM을 사용한다.
    var defaultBPM: Int { pendingSaveItemID.flatMap { unsavedBPM[$0] } ?? session.effectiveTempo }

    private var saveDirectory: URL {
        directoryOverride ?? settings?.saveDirectory ?? MIDIFileWriter.savesDirectory()
    }

    private var savesAutomatically: Bool { (saveModeOverride ?? settings?.saveMode) == .auto }

    init(
        templateManager: TemplateManager,
        settings: SettingsStore? = nil,
        saveDirectory: URL? = nil,
        saveMode: SettingsStore.SaveMode? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        applyLivePreset: @escaping (PresetRef) -> Void = { _ in },
        setMetronomeGrid: @escaping (MetronomeGrid?) -> Void = { _ in }
    ) {
        let initial = templateManager.getDefault()
        input = RecordingMIDIInput(template: initial, now: now)
        currentTemplate = initial
        session = RecordingSession(template: initial)
        self.templateManager = templateManager
        self.settings = settings
        directoryOverride = saveDirectory
        saveModeOverride = saveMode
        self.applyLivePreset = applyLivePreset
        self.setMetronomeGrid = setMetronomeGrid
        templateSubscription = templateManager.didChange.sink { [weak self] in
            self?.refreshCurrentTemplate()
        }
        applyPreset(from: initial)
        if let settings {
            routingSubscription = settings.$disabledSources.combineLatest(settings.$learningTarget, settings.$deviceTriggers)
                .sink { [weak self] disabledSources, learningTarget, triggers in
                    self?.updateMIDIRouting(disabledSources: disabledSources, learningTarget: learningTarget, triggers: triggers)
                }
        }
        scanDiskFiles()
    }

    @discardableResult
    func selectTemplate(id: UUID) -> Bool {
        guard !isRecording,
              let template = templateManager.templates.first(where: { $0.id == id }),
              input.updateTemplate(template, onlyWhenNotRecording: true, publish: enqueue) else { return false }
        publishCurrentTemplate(template)
        return true
    }

    private func refreshCurrentTemplate() {
        let template = templateManager.templates.first(where: { $0.id == currentTemplateID })
            ?? templateManager.getDefault()
        guard template != currentTemplate, input.updateTemplate(template, publish: enqueue) else { return }
        publishCurrentTemplate(template)
    }

    private func publishCurrentTemplate(_ template: Template) {
        guard template != currentTemplate else { return }
        let previous = currentTemplate
        currentTemplate = template
        // Default-star changes leave the preset and the selected template's content intact.
        var previousContent = previous
        previousContent.isDefault = template.isDefault
        if previousContent != template { applyPreset(from: template) }
    }

    private func applyPreset(from template: Template) {
        if let preset = template.tracks.first?.preset { applyLivePreset(preset) }
    }

    // MARK: - Disk scan

    func scanDiskFiles() {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: saveDirectory, includingPropertiesForKeys: [.creationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        let existingURLs = Set(items.flatMap(\.savedURLs))
        var added = false
        for url in entries where url.pathExtension.lowercased() == "mid" {
            guard !existingURLs.contains(url) else { continue }
            if let item = RecordingItem.fromDisk(url: url) {
                items.append(item)
                added = true
            }
        }
        if added { items.sort { $0.date > $1.date } }
    }

    // MARK: - Recording control

    func performRecordingAction(displayedSessionID: UUID?) {
        if let displayedSessionID {
            input.control(.stop(sessionID: displayedSessionID), hostTime: nil, publish: enqueue)
        } else {
            startRecording()
        }
    }

    func startRecording(hostTime: UInt64? = nil, startedAt: Date = Date()) {
        input.control(.start(startedAt), hostTime: hostTime, publish: enqueue)
    }

    func stopRecording(hostTime: UInt64? = nil) {
        input.control(.stop(sessionID: nil), hostTime: hostTime, publish: enqueue)
    }

    nonisolated func receiveMIDI(
        _ event: MIDIEvent, hostTime: UInt64, source: String, play: (MIDIEvent) -> Void = { _ in }
    ) {
        input.receive(event, hostTime: hostTime, source: source, play: play, publish: enqueue)
    }

    nonisolated func updateMIDIRouting(
        disabledSources: Set<String>,
        learningTarget: SettingsStore.LearningTarget?,
        triggers: [String: SettingsStore.DeviceTriggers]
    ) {
        input.updateRouting(disabledSources: disabledSources, learningTarget: learningTarget,
                            triggers: triggers)
    }

    private nonisolated func enqueue(_ result: RecordingMIDIInput.Result) {
        DispatchQueue.main.async { [weak self] in self?.apply(result) }
    }

    private func apply(_ result: RecordingMIDIInput.Result) {
        guard !isShuttingDown else { return }
        switch result {
        case .waiting(let id, let template, let effectiveTempo, let metronome):
            session.waitForFirstNote(template: template, effectiveTempo: effectiveTempo)
            activeRecordingID = id
            setMetronomeGrid(metronome)
        case .started(let start):
            session.start(template: start.template, effectiveTempo: start.effectiveTempo, at: start.date)
            activeRecordingID = start.id
            setMetronomeGrid(start.metronome)
            playRecordingSound(start: true)
        case .templateChanged(let template):
            session.reset(to: template)
        case .tempoChanged(let bpm, let metronome):
            session.updateTempo(bpm)
            if let metronome { setMetronomeGrid(metronome) }
        case .cancelledWaiting(let id, let template):
            guard activeRecordingID == id else { return }
            session.reset(to: template)
            activeRecordingID = nil
            setMetronomeGrid(nil)
        case .stopped(let id, let template):
            guard let stop = input.takeStoppedRecording(id: id) else { return }
            if activeRecordingID == id {
                session.reset(to: template)
                activeRecordingID = nil
                setMetronomeGrid(nil)
                playRecordingSound(start: false)
            }
            storeFinishedRecording(stop, automatically: savesAutomatically)
        case .learned(let trigger, let target):
            settings?.learnTrigger(trigger, for: target)
        }
    }

    private func storeFinishedRecording(_ stop: RecordingMIDIInput.Stop, automatically: Bool) {
        let tracks = stop.capture.finishedTracks(stopHostTime: stop.hostTime)
        guard !tracks.isEmpty, let preset = stop.start.template.tracks.first?.preset else { return }
        // An edit during a take must leave its preset metadata aligned with the captured program.
        let instrumentName = InstrumentList.all.first(where: { $0.id == preset.program })?.name ?? ""
        let fileInfo = MIDIFileInfo(instrumentName: instrumentName,
                                    soundFontName: preset.fontId == "builtin:dls" ? "DLS:System" : "")

        let item = RecordingItem(
            date: stop.date,
            state: .unsaved(tracks: tracks, startHostTime: stop.capture.startHostTime),
            fileInfo: fileInfo
        )
        let bpm = stop.start.effectiveTempo
        unsavedBPM[item.id] = bpm
        items.insert(item, at: 0)
        if automatically {
            save(itemID: item.id, bpm: bpm)
        } else {
            retrySave(itemID: item.id)
        }
    }

    /// 앱 종료 전에 정지가 확정된 자동 저장 테이크를 동기 저장한다.
    func prepareForTermination() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        let stopped = input.finishForTermination()
        setMetronomeGrid(nil)
        session.reset(to: currentTemplate)
        activeRecordingID = nil
        cancelSave()
        if savesAutomatically {
            for stop in stopped { storeFinishedRecording(stop, automatically: true) }
        } else {
            items.removeAll { !$0.isSaved }
            unsavedBPM.removeAll()
        }
    }

    // MARK: - Save / Cancel

    func savePending(bpm: Int) {
        defer { pendingSaveItemID = nil; showBPMSheet = false }

        guard let id = pendingSaveItemID else { return }
        save(itemID: id, bpm: bpm)
    }

    private func save(itemID id: UUID, bpm: Int) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              case .unsaved(let tracks, let startTime) = items[idx].state else { return }

        let info = items[idx].fileInfo
        do {
            let urls = try MIDIFileWriter.save(
                tracks: tracks, startHostTime: startTime,
                bpm: bpm, date: items[idx].date, directory: saveDirectory,
                instrumentName: info.instrumentName,
                soundFontTag:   info.soundFontName
            )
            let duration = RecordingItem.computeDuration(tracks: tracks, startHostTime: startTime)
            items[idx].state = .saved(urls: urls, bpm: bpm, duration: duration)
            unsavedBPM.removeValue(forKey: id)
        } catch {
            print("[RecordingStore] 저장 실패: \(error)")
        }
    }

    func cancelSave() { pendingSaveItemID = nil; showBPMSheet = false }

    func retrySave(itemID: UUID) {
        guard pendingSaveItemID == nil, !showBPMSheet, items.contains(where: { $0.id == itemID && !$0.isSaved }) else { return }
        pendingSaveItemID = itemID
        showBPMSheet = true
        if !savesAutomatically { onStudioPresentationRequested?() }
    }

    // MARK: - BPM edit

    func editBPM(itemID: UUID, newBPM: Int) {
        guard let idx = items.firstIndex(where: { $0.id == itemID }),
              case .saved(let urls, _, _) = items[idx].state else { return }

        for url in urls {
            guard let result = try? MIDIFileReader.parse(url: url) else { continue }
            // 메타 이벤트(악기명 / 사운드폰트 태그)를 원본에서 읽어 그대로 보존
            let newData = MIDIFileWriter.buildSMFFromTicks(
                tickEvents: result.tickEvents, ppqn: result.ppqn, bpm: newBPM,
                instrumentName: result.instrumentName, soundFontTag: result.soundFontTag)
            try? newData.write(to: url)
        }
        let duration = items[idx].duration ?? 0
        items[idx].state = .saved(urls: urls, bpm: newBPM, duration: duration)
    }

    // MARK: - Delete

    func deleteItem(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        for url in items[idx].savedURLs { try? FileManager.default.removeItem(at: url) }
        items.remove(at: idx)
        unsavedBPM.removeValue(forKey: id)
    }

    // MARK: - Sound feedback

    /// settings.playRecordingSound가 켜져 있을 때 효과음 재생.
    /// 메인 스레드에서 안전하게 실행하기 위해 DispatchQueue.main으로 감쌈.
    private func playRecordingSound(start: Bool) {
        guard settings?.playRecordingSound == true else { return }
        let soundName: NSSound.Name = start ? .init("Ping") : .init("Pop")
        DispatchQueue.main.async {
            NSSound(named: soundName)?.play()
        }
    }
}
