import Foundation
import AppKit
import Combine
import CoreMIDI
import Darwin

/// 레코딩 상태 관리 + 저장된/미저장 항목 목록을 담당.
/// MIDI 입력은 락으로 보호된 캡처에 기록하고, 완료된 전환을 메인 큐에서 반영한다.
@MainActor
final class RecordingStore: ObservableObject {
    @Published private(set) var items: [RecordingItem] = []
    /// Shared by the armed and recording states so a displayed Stop stays bound to one session.
    @Published private(set) var activeRecordingID: UUID?
    @Published var showBPMSheet = false
    @Published private(set) var currentTemplate: Template

    @Published private(set) var livePreset: SoundFontPresetLoad?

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
    private let liveScoreWindow: LiveScoreWindowController?
    private let resolvePreset: (PresetRef) -> ResolvedSoundFontPreset
    private let applyLivePreset: (ResolvedSoundFontPreset) -> SoundFontPresetLoad
    private var lastResolvedPreset: ResolvedSoundFontPreset?
    private let setMetronomeGrid: (MetronomeGrid?) -> Void
    private var templateSubscription: AnyCancellable?
    private var routingSubscription: AnyCancellable?
    private var isShuttingDown = false
    private var needsPresetRefresh = false
    var isRecording: Bool { session.state == .recording }

    /// 재시도할 때도 해당 녹음의 세션 BPM을 사용한다.
    var defaultBPM: Int { pendingSaveItemID.flatMap { unsavedBPM[$0] } ?? session.effectiveTempo }

    var defaultTimeSignature: TimeSignature {
        items.first { $0.id == pendingSaveItemID }?.timeSignature ?? currentTemplate.timeSignature
    }

    private var saveDirectory: URL {
        directoryOverride ?? settings?.saveDirectory ?? MIDIFileWriter.savesDirectory()
    }

    private var savesAutomatically: Bool { (saveModeOverride ?? settings?.saveMode) == .auto }

    init(
        templateManager: TemplateManager,
        settings: SettingsStore? = nil,
        midiSources: AnyPublisher<[MIDIInputSource], Never>? = nil,
        saveDirectory: URL? = nil,
        saveMode: SettingsStore.SaveMode? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        resolvePreset: @escaping (PresetRef) -> ResolvedSoundFontPreset = {
            SoundFontPresetResolver.resolve($0, fonts: [])
        },
        applyLivePreset: @escaping (ResolvedSoundFontPreset) -> SoundFontPresetLoad = { .loaded($0) },
        setMetronomeGrid: @escaping (MetronomeGrid?) -> Void = { _ in },
        liveScoreWindow: (any LiveScoreWindowPresenting)? = nil
    ) {
        let initial = templateManager.getDefault()
        let selected = initial.tracks.first.map { resolvePreset($0.preset) }
        let initialPreset = selected.map(applyLivePreset)
        input = RecordingMIDIInput(template: initial, resolvedPreset: initialPreset?.applied, now: now)
        livePreset = initialPreset
        currentTemplate = initial
        session = RecordingSession(template: initial)
        self.templateManager = templateManager
        self.settings = settings
        directoryOverride = saveDirectory
        saveModeOverride = saveMode
        self.resolvePreset = resolvePreset
        self.applyLivePreset = applyLivePreset
        lastResolvedPreset = selected
        self.setMetronomeGrid = setMetronomeGrid
        self.liveScoreWindow = liveScoreWindow.map(LiveScoreWindowController.init(window:))
        templateSubscription = templateManager.didChange.sink { [weak self] in
            self?.refreshCurrentTemplate()
        }
        if let settings {
            let sourceUpdates = midiSources?.map(Optional.some).eraseToAnyPublisher()
                ?? Just(nil).eraseToAnyPublisher()
            routingSubscription = settings.midiRoutingDidChange.prepend(()).combineLatest(sourceUpdates)
                .sink { [weak self, weak settings] _, sources in
                    guard let self, let settings else { return }
                    let endpointNames = (sources ?? []).reduce(into: [MIDIEndpointRef: String]()) {
                        $0[$1.id] = $1.displayName
                    }
                    let names = Set(endpointNames.values)
                    let routingNames = self.input.sourceNamesForRoutingUpdate().union(names)
                    let routing = settings.resolvedMIDIRouting(for: Array(routingNames))
                    self.input.updateRouting(.init(endpointNames: endpointNames,
                                                   availableSources: sources.map { _ in names },
                                                   disabledSources: routing.disabledSources,
                                                   triggers: routing.triggers,
                                                   learningTarget: settings.learningTarget))
                }
        }
        scanDiskFiles()
    }

    @discardableResult
    func selectTemplate(id: UUID) -> Bool {
        guard !isRecording,
              let template = templateManager.templates.first(where: { $0.id == id }) else { return false }
        return updateCurrentTemplate(template, onlyWhenNotRecording: true)
    }

    private func refreshCurrentTemplate() {
        let template = templateManager.templates.first(where: { $0.id == currentTemplateID })
            ?? templateManager.getDefault()
        if template != currentTemplate { _ = updateCurrentTemplate(template) }
    }

    private func updateCurrentTemplate(_ template: Template, onlyWhenNotRecording: Bool = false) -> Bool {
        guard !isShuttingDown else { return false }
        let selected = template.tracks.first.map { resolvePreset($0.preset) }
        let presetToLoad = selected == lastResolvedPreset ? nil : selected
        switch input.updateTemplate(template, loading: presetToLoad, onlyWhenNotRecording: onlyWhenNotRecording,
                                    publish: enqueue) {
        case .rejected: return false
        case .updated: break
        case .deferred: needsPresetRefresh = true
        case .load(let update): loadLivePreset(update)
        }
        if currentTemplate != template { currentTemplate = template }
        return true
    }

    func refreshLivePreset() {
        guard !isShuttingDown, let requested = currentTemplate.tracks.first?.preset else { return }
        let selected = resolvePreset(requested)
        // MIDI transport can arm a session before the main queue has applied its UI result.
        guard let update = input.updateIdlePreset(selected) else {
            needsPresetRefresh = true
            return
        }
        loadLivePreset(update)
    }

    private func loadLivePreset(_ update: RecordingMIDIInput.PresetUpdate) {
        needsPresetRefresh = false
        let load = applyLivePreset(update.selected)
        input.finishPresetUpdate(update, with: load)
        lastResolvedPreset = update.selected
        if livePreset != load { livePreset = load }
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

    func drainLiveScore(id: UUID, into spare: inout LiveScoreFeed) {
        input.drainLiveScore(id: id, into: &spare)
    }

    nonisolated func receiveMIDI(
        _ event: MIDIEvent, hostTime: UInt64, source: String, play: (MIDIEvent) -> Void = { _ in }
    ) {
        input.receive(event, hostTime: hostTime, source: source, play: play, publish: enqueue)
    }

    nonisolated func receiveMIDI(
        from endpoint: MIDIEndpointRef, events: MIDIManager.PacketEvents, play: @escaping (MIDIEvent) -> Void = { _ in }
    ) {
        input.receive(from: endpoint, events: events, play: play, publish: enqueue)
    }

    nonisolated func updateMIDIRouting(
        disabledSources: Set<String>,
        learningTarget: SettingsStore.LearningTarget?,
        triggers: [String: SettingsStore.DeviceTriggers]
    ) {
        input.updateRouting(.init(disabledSources: disabledSources, triggers: triggers, learningTarget: learningTarget))
    }

    private nonisolated func enqueue(_ result: RecordingMIDIInput.Result) {
        DispatchQueue.main.async { [weak self] in self?.apply(result) }
    }

    private func synchronizeScoreWindow(id: UUID) {
        liveScoreWindow?.synchronize(id: id, session: session) { [weak self] spare in
            self?.drainLiveScore(id: id, into: &spare)
        }
    }

    private func apply(_ result: RecordingMIDIInput.Result) {
        guard !isShuttingDown else { return }
        switch result {
        case .waiting(let id, let template, let effectiveTempo, let metronome):
            session.waitForFirstNote(template: template, effectiveTempo: effectiveTempo)
            activeRecordingID = id
            setMetronomeGrid(metronome)
            synchronizeScoreWindow(id: id)
        case .started(let start):
            session.start(template: start.template, effectiveTempo: start.effectiveTempo,
                          resolvedPreset: input.resolvedPreset(for: start), at: start.date)
            activeRecordingID = start.id
            setMetronomeGrid(start.metronome)
            playRecordingSound(start: true)
            synchronizeScoreWindow(id: start.id)
        case .templateChanged(let template):
            session.reset(to: template)
        case .tempoChanged(let bpm, let metronome):
            session.updateTempo(bpm)
            if let metronome { setMetronomeGrid(metronome) }
            if let id = activeRecordingID { synchronizeScoreWindow(id: id) }
        case .cancelledWaiting(let id, let template):
            guard activeRecordingID == id else { return }
            liveScoreWindow?.finish(id: id, item: nil, sessionBPM: session.effectiveTempo,
                                    meter: session.template.timeSignature, tracks: [:], origin: 0)
            session.reset(to: template)
            activeRecordingID = nil
            setMetronomeGrid(nil)
            if needsPresetRefresh { refreshLivePreset() }
        case .stopped(let id, let template):
            guard let stop = input.takeStoppedRecording(id: id) else { return }
            if activeRecordingID == id {
                session.reset(to: template)
                activeRecordingID = nil
                setMetronomeGrid(nil)
                playRecordingSound(start: false)
            }
            storeFinishedRecording(stop, automatically: savesAutomatically)
            if needsPresetRefresh { refreshLivePreset() }
        case .learned(let trigger, let target):
            settings?.learnTrigger(trigger, for: target)
        }
    }

    private func storeFinishedRecording(_ stop: RecordingMIDIInput.Stop, automatically: Bool) {
        var tracks = stop.capture.finishedTracks(stopHostTime: stop.hostTime)
        let bpm = stop.start.effectiveTempo
        let meter = MIDIFileWriter.normalizedTimeSignature(stop.start.template.timeSignature)
        let origin = stop.capture.startHostTime
        guard !tracks.isEmpty else {
            liveScoreWindow?.finish(id: stop.start.id, item: nil, sessionBPM: bpm,
                                    meter: meter, tracks: tracks, origin: origin)
            return
        }
        if let actualProgram = stop.start.resolvedPreset?.preset.program ?? stop.start.template.tracks.first?.preset.program {
            // The capture seeds its initial PC before a concurrent preset load can report a fallback.
            let program = UInt8(clamping: min(actualProgram, 127))
            tracks = tracks.mapValues { events in
                guard let first = events.first, case .programChange(let channel, let original) = first.event,
                      program != original else { return events }
                var corrected = events
                corrected[0] = TimedMIDIEvent(event: .programChange(channel: channel, program: program),
                                             hostTime: first.hostTime)
                return corrected
            }
        }
        let fileInfo = stop.start.resolvedPreset.map {
            MIDIFileInfo(instrumentName: $0.preset.name, soundFontName: SoundFontMIDIMetadata.encode($0.reference))
        } ?? .empty

        let item = RecordingItem(
            date: stop.date,
            state: .unsaved(tracks: tracks, startHostTime: stop.capture.startHostTime),
            fileInfo: fileInfo,
            timeSignature: meter
        )
        unsavedBPM[item.id] = bpm
        items.insert(item, at: 0)
        if automatically { save(itemID: item.id, bpm: bpm) }
        if !isShuttingDown {
            let finalItem = items.first { $0.id == item.id }
            liveScoreWindow?.finish(id: stop.start.id, item: finalItem, sessionBPM: bpm,
                                    meter: meter, tracks: tracks, origin: origin)
        }
        if !automatically { retrySave(itemID: item.id) }
    }

    /// 앱 종료 전에 정지가 확정된 자동 저장 테이크를 동기 저장한다.
    func prepareForTermination() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        let stopped = input.finishForTermination()
        setMetronomeGrid(nil)
        session.reset(to: currentTemplate)
        if let id = activeRecordingID { liveScoreWindow?.end(id: id) }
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

    func savePending(bpm: Int, timeSignature: TimeSignature? = nil) {
        defer { pendingSaveItemID = nil; showBPMSheet = false }

        guard let id = pendingSaveItemID else { return }
        save(itemID: id, bpm: bpm, timeSignature: timeSignature)
    }

    private func save(itemID id: UUID, bpm: Int, timeSignature: TimeSignature? = nil) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              case .unsaved(let tracks, let startTime) = items[idx].state else { return }

        let info = items[idx].fileInfo
        let signature = MIDIFileWriter.normalizedTimeSignature(timeSignature ?? items[idx].timeSignature)
        do {
            let urls = try MIDIFileWriter.save(
                tracks: tracks, startHostTime: startTime,
                bpm: bpm, timeSignature: signature, date: items[idx].date, directory: saveDirectory,
                instrumentName: info.instrumentName,
                soundFontTag:   info.soundFontName
            )
            let duration = RecordingItem.computeDuration(tracks: tracks, startHostTime: startTime)
            items[idx].timeSignature = signature
            items[idx].state = .saved(urls: urls, bpm: bpm, duration: duration)
            unsavedBPM.removeValue(forKey: id)
            if !isShuttingDown { liveScoreWindow?.saved(item: items[idx]) }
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

    // MARK: - BPM and time signature edit

    @discardableResult
    func editBPM(
        itemID: UUID, newBPM: Int, timeSignature: TimeSignature? = nil,
        displayedBPM: Int? = nil, displayedTimeSignature: TimeSignature? = nil,
        beforeReplacingEdit: (URL) throws -> Void = { _ in },
        writeStagedEdit: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .withoutOverwriting) }
    ) -> Result<RecordingItem, Error> {
        guard let idx = items.firstIndex(where: { $0.id == itemID }),
              case .saved(let urls, let savedBPM, let duration) = items[idx].state,
              !urls.isEmpty else { return .failure(EditError.recordingUnavailable) }

        let bpm = newBPM == (displayedBPM ?? savedBPM) ? nil : newBPM
        let signature = timeSignature == displayedTimeSignature ? nil : timeSignature
        var staged: [StagedEdit] = []
        var recoveryDirectories: [URL] = []
        let fileManager = FileManager.default
        defer {
            for edit in staged where !recoveryDirectories.contains(edit.directory) {
                try? fileManager.removeItem(at: edit.directory)
            }
        }

        do {
            var firstBPM = savedBPM
            var firstSignature = items[idx].timeSignature
            let originals = try urls.map { url in
                let attributes = try fileManager.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw EditError.unsupportedFile
                }
                let data = try Data(contentsOf: url)
                return (url: url, data: data, permissions: attributes[.posixPermissions])
            }
            for (index, original) in originals.enumerated() {
                let (url, data, permissions) = original
                let edited = try MIDIFileWriter.editingMetadata(
                    in: data, bpm: bpm, timeSignature: signature)
                if index == 0 {
                    firstBPM = edited.bpm
                    firstSignature = edited.timeSignature
                }
                guard edited.data != data else { continue }

                let directory = url.deletingLastPathComponent().appendingPathComponent(".impromptu-edit-\(UUID())")
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
                let edit = StagedEdit(destination: url, directory: directory, replacementData: edited.data)
                staged.append(edit)
                try fileManager.copyItem(at: url, to: edit.original)
                guard try Data(contentsOf: edit.original) == data else { throw EditError.fileChanged }
                try writeStagedEdit(edited.data, edit.replacement)
                if let permissions {
                    try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: edit.replacement.path)
                }
            }
            var committed: [(edit: StagedEdit, identity: FileIdentity)] = []
            do {
                for edit in staged {
                    let identity = try FileIdentity(url: edit.replacement)
                    let originalData = try Data(contentsOf: edit.original)
                    try beforeReplacingEdit(edit.destination)
                    guard Self.matchesEditFile(edit.destination, data: originalData) else {
                        throw EditError.fileChanged
                    }
                    try Self.renameEditFile(edit.replacement, to: edit.destination)
                    committed.append((edit, identity))
                }
            } catch {
                var externalChanges = false
                for (edit, identity) in committed.reversed() {
                    guard Self.matchesEditFile(edit.destination, data: edit.replacementData, identity: identity) else {
                        externalChanges = true
                        recoveryDirectories.append(edit.directory)
                        continue
                    }
                    do {
                        try Self.renameEditFile(edit.original, to: edit.destination)
                    } catch {
                        recoveryDirectories.append(edit.directory)
                    }
                }
                if externalChanges { throw EditError.rollbackConflict(error, recoveryDirectories) }
                if !recoveryDirectories.isEmpty { throw EditError.rollbackFailed(error, recoveryDirectories) }
                throw error
            }

            items[idx].timeSignature = firstSignature
            items[idx].state = .saved(urls: urls, bpm: firstBPM, duration: duration)
            return .success(items[idx])
        } catch {
            print("[RecordingStore] MIDI 편집 실패: \(error.localizedDescription) [\(error)]")
            return .failure(error)
        }
    }

    enum EditError: LocalizedError {
        case recordingUnavailable
        case unsupportedFile
        case fileChanged
        case rollbackFailed(Error, [URL])
        case rollbackConflict(Error, [URL])

        var errorDescription: String? {
            switch self {
            case .fileChanged:
                String(localized: "bpm.edit.error.file_changed")
            case .rollbackConflict:
                String(localized: "bpm.edit.error.rollback_conflict")
            default:
                String(localized: "bpm.edit.error")
            }
        }
    }

    private struct StagedEdit {
        let destination: URL
        let directory: URL
        let replacementData: Data
        var original: URL { directory.appendingPathComponent("original") }
        var replacement: URL { directory.appendingPathComponent("replacement") }
    }

    private struct FileIdentity: Equatable {
        let device: NSNumber
        let inode: NSNumber
        let type: FileAttributeType?
        let modificationDate: Date?

        init(url: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else {
                throw EditError.unsupportedFile
            }
            self.device = device
            self.inode = inode
            self.type = attributes[.type] as? FileAttributeType
            self.modificationDate = attributes[.modificationDate] as? Date
        }
    }

    private static func matchesEditFile(_ url: URL, data: Data, identity: FileIdentity? = nil) -> Bool {
        guard let before = try? FileIdentity(url: url), before.type == .typeRegular,
              identity == nil || before == identity,
              let current = try? Data(contentsOf: url), current == data else { return false }
        return (try? FileIdentity(url: url)) == before
    }

    private static func renameEditFile(_ source: URL, to destination: URL) throws {
        // The staging directory is on the destination's volume, so rename replaces atomically.
        try source.withUnsafeFileSystemRepresentation { sourcePath in
            try destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { throw EditError.unsupportedFile }
                guard Darwin.rename(sourcePath, destinationPath) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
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
