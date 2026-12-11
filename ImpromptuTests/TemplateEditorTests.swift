import Foundation
import Testing
@testable import Impromptu

struct TemplateEditorTests {
    @Test func validatesTrimmedNameAndExcludesSameID() {
        let template = Template.makeDefault()
        let templates = [template]
        #expect(TemplateInputValidation.nameError("", excluding: template.id, in: templates) == .empty)
        #expect(TemplateInputValidation.nameError(" \t\n", excluding: template.id, in: templates) == .empty)
        #expect(TemplateInputValidation.nameError(" Default ", excluding: UUID(), in: templates) == .duplicate)
        #expect(TemplateInputValidation.nameError(" Default ", excluding: template.id, in: templates) == nil)
        #expect(TemplateInputValidation.nameError("Waltz", excluding: UUID(), in: templates) == nil)
    }

    @Test func validatesNumeratorBoundaries() {
        #expect(TemplateInputValidation.numerator("0") == nil)
        #expect(TemplateInputValidation.numerator("1") == 1)
        #expect(TemplateInputValidation.numerator("32") == 32)
        #expect(TemplateInputValidation.numerator("33") == nil)
        #expect(TemplateInputValidation.numerator("1.5") == nil)
    }

    @Test func validatesAllowedDenominators() {
        for value in [2, 4, 8, 16] {
            #expect(TemplateInputValidation.denominator(String(value)) == value)
        }
        for value in ["3", "32", "4.0", ""] {
            #expect(TemplateInputValidation.denominator(value) == nil)
        }
    }

    @Test func validatesBPMBoundaries() {
        #expect(TemplateInputValidation.bpm("39") == nil)
        #expect(TemplateInputValidation.bpm("40") == 40)
        #expect(TemplateInputValidation.bpm("240") == 240)
        #expect(TemplateInputValidation.bpm("241") == nil)
        #expect(TemplateInputValidation.bpm("100.5") == nil)
    }

    @Test func numbersNewNamesInBothLocales() {
        for base in ["새 템플릿", "New Template"] {
            var first = Template.makeDefault()
            first.name = " \(base) "
            var second = Template.makeDefault()
            second.name = "\(base) 2"
            #expect(TemplateInputValidation.newName(base: base, in: []) == base)
            #expect(TemplateInputValidation.newName(base: base, in: [first]) == "\(base) 2")
            #expect(TemplateInputValidation.newName(base: base, in: [first, second]) == "\(base) 3")
        }
    }

    @Test func newDraftCopiesValuesWithNewIDs() {
        var source = Template.makeDefault()
        source.tempo = Tempo(bpm: 157, isFreeTempo: false)
        source.timeSignature = TimeSignature(numerator: 7, denominator: 8)
        let draft = TemplateDraft.newTemplate(from: source, name: "New Template")

        #expect(draft.id != source.id)
        #expect(draft.tracks[0].id != source.tracks[0].id)
        source.id = draft.id
        source.tracks[0].id = draft.tracks[0].id
        source.isDefault = false
        source.name = "New Template"
        #expect(draft == source)
    }

    @Test func freeTempoForcesMetronomeOffAndRestoresPreviousChoice() {
        for enabled in [false, true] {
            var template = Template.makeDefault()
            template.metronomeEnabled = enabled
            var draft = TemplateDraft(template)
            draft.template.tempo.isFreeTempo = true
            #expect(!draft.metronomeEnabled)
            draft.metronomeEnabled = !enabled
            #expect(draft.validatedTemplate(in: [])?.metronomeEnabled == false)
            #expect(draft.validatedTemplate(in: [])?.tempo.bpm == 120)

            draft.template.tempo.isFreeTempo = false
            #expect(draft.metronomeEnabled == enabled)
            #expect(draft == TemplateDraft(template))
        }
    }

    @Test func validatesDraftAndTrimsPersistedName() {
        let template = Template.makeDefault()
        var draft = TemplateDraft(template)
        draft.template.name = " Waltz \n"
        draft.bpm = "90"
        draft.numerator = "3"
        #expect(draft.validatedTemplate(in: [template])?.name == "Waltz")
        #expect(draft.validatedTemplate(in: [template])?.tempo.bpm == 90)
        #expect(draft.validatedTemplate(in: [template])?.timeSignature == TimeSignature(numerator: 3, denominator: 4))
        draft.denominator = "5"
        #expect(draft.validatedTemplate(in: [template]) == nil)
    }

    @Test func defaultRequestIsUnavailableForAnExistingDefault() {
        let state = TemplateEditorState(Template.makeDefault())
        #expect(!state.canRequestDefault)
        state.requestDefault()
        #expect(!state.hasChanges)
    }

    @Test func defaultRequestOnlyChangesDraftAndCannotBeToggledOff() {
        var template = Template.makeDefault()
        template.isDefault = false
        let state = TemplateEditorState(template)
        #expect(state.canRequestDefault)

        state.requestDefault()
        #expect(state.hasChanges)
        #expect(state.original.template == template)
        #expect(state.draft.template.isDefault)
        #expect(!state.canRequestDefault)

        state.requestDefault()
        #expect(state.draft.template.isDefault)
    }
}

extension TemplateEditorTests {
    @Test func groupsDLSAndSF2GMByInstrumentCategory() throws {
        guard case .gm(let dlsCategories, let dlsBanks) = TemplatePresetMenu.make(for: .dls) else {
            Issue.record("Expected DLS GM categories")
            return
        }
        #expect(dlsCategories.map(\.name) == InstrumentList.categories)
        #expect(dlsCategories.flatMap(\.entries).map(\.reference.name) == InstrumentList.all.map(\.name))
        #expect(dlsBanks.isEmpty)

        let gm = (0..<128).map { SoundFontPreset(bank: 0, program: $0, name: "SF2 \($0)") }
        let font = fixtureFont(gm + [
            .init(bank: 5, program: 9, name: "Extra"),
            .init(bank: 2, program: 23, name: "Alternate"),
            .init(bank: 128, program: 0, name: "Drums")
        ])
        guard case .gm(let categories, let banks) = TemplatePresetMenu.make(for: font) else {
            Issue.record("Expected SF2 GM categories")
            return
        }
        #expect(categories.map(\.name) == InstrumentList.categories)
        #expect(categories.flatMap(\.entries).map(\.reference.name) == gm.map(\.name))
        #expect(banks.map(\.number) == [2, 5])
        #expect(banks.flatMap(\.entries).map(\.reference.name) == ["Alternate", "Extra"])
    }

    @Test func groupsNonGMByBankAndRecognizesSinglePreset() {
        let one = SoundFontPreset(bank: 0, program: 1, name: "First")
        let two = SoundFontPreset(bank: 3, program: 9, name: "Other")
        let font = fixtureFont([two, one])
        guard case .banks(let banks) = TemplatePresetMenu.make(for: font) else {
            Issue.record("Expected bank sections")
            return
        }
        #expect(banks.map(\.number) == [0, 3])
        #expect(banks.flatMap(\.entries).map(\.number) == ["0:1", "3:9"])
        #expect(banks.flatMap(\.entries).map(\.reference.name) == ["First", "Other"])

        guard case .single(let entry) = TemplatePresetMenu.make(for: fixtureFont([two])) else {
            Issue.record("Expected a static single preset")
            return
        }
        #expect(entry.reference.name == two.name)
    }

    @Test func choosesZeroZeroOrFirstSortedPresetOnFontChange() throws {
        let zero = SoundFontPreset(bank: 0, program: 0, name: "Zero")
        let first = SoundFontPreset(bank: 0, program: 8, name: "Eight")
        let later = SoundFontPreset(bank: 1, program: 1, name: "Later")
        let firstFont = fixtureFont([later, first, zero])
        let secondFont = fixtureFont([later, first])
        var draft = TemplateDraft(.makeDefault())
        draft.selectPreset(try #require(TemplatePresetMenu.firstPreset(in: firstFont)))
        #expect(draft.preset == PresetRef(fontId: "Fixture", bank: 0, program: 0, name: "Zero"))
        draft.selectPreset(try #require(TemplatePresetMenu.firstPreset(in: secondFont)))
        #expect(draft.preset == PresetRef(fontId: "Fixture", bank: 0, program: 8, name: "Eight"))
    }

    @Test func distinguishesFileAndLoadWarningsWithoutBlockingSave() {
        var draft = TemplateDraft(.makeDefault())
        let preset = PresetRef(fontId: "Missing", bank: 3, program: 9, name: "Other")
        draft.selectPreset(preset)
        let missing = SoundFontPresetResolver.resolve(preset, fonts: [.dls])
        #expect(TemplatePresetMenu.warning(resolution: missing.status, preview: nil) == .missingFile)
        #expect(TemplatePresetMenu.warning(resolution: .normal, preview: .failed(preset)) == .loadFailed)
        let fallback = SoundFontPresetResolver.dls(for: preset, status: .loadFailed)
        #expect(TemplatePresetMenu.warning(resolution: .normal, preview: .loaded(fallback)) == .loadFailed)
        #expect(TemplatePresetMenu.warning(resolution: .normal, preview: nil) == nil)
        #expect(draft.validatedTemplate(in: [])?.tracks.first?.preset == preset)
    }

    @Test @MainActor func auditionsLatestChoiceAndRestoresOrPromotesOnEditorExit() async throws {
        try await withPreview { preview, store, manager, loads in
            let editor = UUID()
            let otherEditor = UUID()
            let original = try #require(store.currentTemplate.tracks.first?.preset)
            let first = dlsReference(9)
            let last = dlsReference(10)
            preview.select(first, editor: editor)
            preview.select(last, editor: otherEditor)
            preview.close(editor: editor)
            #expect(loads.programs == [original.program, first.program, last.program])
            #expect(preview.result(for: first, editor: editor) == nil)
            #expect(preview.result(for: last, editor: otherEditor)?.applied?.reference == last)
            #expect(store.livePreset?.applied?.reference == original)
            preview.close(editor: otherEditor)
            #expect(loads.programs.last == original.program)

            var other = TemplateDraft.newTemplate(from: store.currentTemplate, name: "Other")
            other.tracks[0].preset = first
            preview.select(first, editor: editor)
            try preview.save { try manager.save(other) }
            preview.close(editor: editor)
            #expect(loads.programs.suffix(2) == [first.program, original.program])
            #expect(store.currentTemplate.id != other.id)

            var current = store.currentTemplate
            current.tracks[0].preset = last
            preview.select(last, editor: editor)
            let countAfterAudition = loads.programs.count
            try preview.save { try manager.save(current) }
            preview.close(editor: editor)
            #expect(loads.programs.count == countAfterAudition)
            #expect(store.livePreset?.applied?.reference == last)
        }
    }

    @Test(arguments: [RecordingStartMode.firstNote, .immediate])
    @MainActor func blocksAuditionAndDefersSavedPresetDuringSession(mode: RecordingStartMode) async throws {
        try await withPreview { preview, store, manager, loads in
            var current = store.currentTemplate
            current.recordingStartMode = mode
            try manager.save(current)
            await drainPreviewQueue()

            let initialLoadCount = loads.programs.count
            let editor = UUID()
            let edited = dlsReference(9)
            store.startRecording(hostTime: 100)
            // The input transport is busy before its state reaches SwiftUI.
            preview.select(edited, editor: editor)
            #expect(loads.programs.count == initialLoadCount)
            await drainPreviewQueue()
            #expect(preview.isSessionActive)

            preview.select(edited, editor: editor)
            current.tracks[0].preset = edited
            try preview.save { try manager.save(current) }
            preview.close(editor: editor)
            #expect(loads.programs.count == initialLoadCount)
            #expect(store.currentTemplate.tracks.first?.preset == edited)

            store.stopRecording(hostTime: 101)
            await drainPreviewQueue()
            #expect(!preview.isSessionActive)
            #expect(loads.programs.count == initialLoadCount + 1)
            #expect(loads.programs.last == edited.program)
        }
    }

    @Test(arguments: [RecordingStartMode.firstNote, .immediate], [false, true])
    @MainActor func midiStartRestoresOnlyAnActiveAudition(mode: RecordingStartMode, auditioning: Bool) async throws {
        try await withPreview { preview, store, manager, loads in
            var current = store.currentTemplate
            current.recordingStartMode = mode
            try manager.save(current)
            await drainPreviewQueue()
            let original = try #require(current.tracks.first?.preset)
            let editor = UUID()
            let audition = dlsReference(9)
            if auditioning { preview.select(audition, editor: editor) }
            let beforeStart = loads.programs
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                                    triggers: ["Test": .init(start: .init(kind: .cc, number: 24))])
            store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 127), hostTime: 100, source: "Test")
            await drainPreviewQueue()

            let afterStart = auditioning ? beforeStart + [original.program] : beforeStart
            #expect(loads.programs == afterStart)
            #expect(store.session.state == (mode == .firstNote ? .waitingForFirstNote : .recording))
            #expect(preview.isSessionActive)
            #expect(preview.result(for: audition, editor: editor) == nil)
            #expect(store.livePreset?.applied?.reference == original)

            // Folder rescan and output restart both call the regular refresh.
            store.refreshLivePreset()
            store.refreshLivePreset()
            #expect(loads.programs == afterStart)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: 101, source: "Test")
            await drainPreviewQueue()
            #expect(loads.programs == afterStart)
            #expect(store.session.state == .recording)
            store.stopRecording(hostTime: 102)
            await drainPreviewQueue()

            #expect(!preview.isSessionActive)
            #expect(preview.result(for: audition, editor: editor) == nil)
            #expect(loads.programs == afterStart + [original.program])
            preview.close(editor: editor)
            #expect(loads.programs == afterStart + [original.program])
        }
    }

    @Test @MainActor func auditionRestoreTargetsSessionSnapshotAndReconcilesAFinishedTake() throws {
        var template = Template.makeDefault()
        let request = PresetRef(fontId: "Fixture", bank: 2, program: 23, name: "Requested")
        template.tracks[0].preset = request
        let snapshot = ResolvedSoundFontPreset(status: .normal, fontID: request.fontId, fontName: request.fontId,
                                               path: URL(fileURLWithPath: "/Fixture.sf2"),
                                               preset: .init(bank: 2, program: 9, name: "First"), requested: request)
        let input = RecordingMIDIInput(template: template, resolvedPreset: snapshot, now: { Date() })
        var started: RecordingMIDIInput.Start?
        input.control(.start(Date()), hostTime: 100) {
            if case .started(let start) = $0 { started = start }
        }
        let start = try #require(started)
        let unrelated = SoundFontPresetResolver.dls(for: dlsReference(10))
        #expect(input.updateIdlePreset(unrelated) == nil)
        let stale = RecordingMIDIInput.AuditionRestore(sessionID: UUID())
        RecordingMIDIInput.$auditionRestore.withValue(stale) {
            #expect(input.updateIdlePreset(unrelated) == nil)
        }
        let restore = RecordingMIDIInput.AuditionRestore(sessionID: start.id)
        let update = try RecordingMIDIInput.$auditionRestore.withValue(restore) {
            let accepted = try #require(input.updateIdlePreset(unrelated))
            #expect(input.updateIdlePreset(unrelated) == nil)
            return accepted
        }
        #expect(restore.needsCanonicalRefresh)
        #expect(update.selected == snapshot)
        input.control(.stop(sessionID: start.id), hostTime: 101) { _ in }
        let fallback = SoundFontPresetResolver.dls(for: request, status: .loadFailed)
        input.finishPresetUpdate(update, with: .loaded(fallback))
        let stopped = try #require(input.takeStoppedRecording(id: start.id))
        #expect(stopped.start.resolvedPreset == fallback)
    }

    private func fixtureFont(_ presets: [SoundFontPreset]) -> StudioSoundFont {
        StudioSoundFont(id: "Fixture", displayName: "Fixture",
                        path: URL(fileURLWithPath: "/Fixture.sf2"), presets: presets)
    }

    private func dlsReference(_ program: Int) -> PresetRef {
        PresetRef(fontId: StudioSoundFont.dlsID, bank: 0, program: program, name: InstrumentList.all[program].name)
    }

    @MainActor
    private final class PreviewLoads {
        var programs: [Int] = []
    }

    @MainActor
    private func withPreview(
        _ body: (TemplatePresetPreview, RecordingStore, TemplateManager, PreviewLoads) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = TemplateManager(storageDirectory: directory, userDefaults: defaults)
        let fonts = SoundFontManager(defaults: defaults, defaultFolder: directory)
        let loads = PreviewLoads()
        let preview = TemplatePresetPreview(fonts: fonts) { resolved in
            loads.programs.append(resolved.preset.program)
            return .loaded(resolved)
        }
        let store = RecordingStore(templateManager: manager, saveDirectory: directory, saveMode: .dialog,
                                   resolvePreset: fonts.resolve, applyLivePreset: preview.applyCanonical)
        preview.attach(to: store)
        try await body(preview, store, manager, loads)
    }

    @MainActor
    private func drainPreviewQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

// This file is already part of the test target, which lists its sources explicitly.
struct LocalizationTests {
    @Test func koreanAndEnglishHaveTheSameKeys() throws {
        let korean = try catalog("ko")
        let english = try catalog("en")
        let missingInKorean = Set(english.keys).subtracting(korean.keys).sorted()
        let missingInEnglish = Set(korean.keys).subtracting(english.keys).sorted()

        #expect(missingInKorean.isEmpty, "Missing in Korean: \(missingInKorean)")
        #expect(missingInEnglish.isEmpty, "Missing in English: \(missingInEnglish)")
    }

    @Test func englishValuesDoNotContainHangulSyllables() throws {
        let english = try catalog("en")
        let keysWithHangul = english.filter { _, value in
            value.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
        }.keys.sorted()

        #expect(keysWithHangul.isEmpty, "English values containing Hangul: \(keysWithHangul)")
    }

    @Test func sourceReferencesExistInBothCatalogs() throws {
        let korean = try catalog("ko")
        let english = try catalog("en")
        let sharedKeys = Set(korean.keys).intersection(english.keys)
        // Indirect keys use these namespaces in typed properties, switch cases, and view helpers.
        let namespacedLiteral = #"("(?:app|menubar|studio|settings|templates|trigger|bpm|score|instrument)\.[\w.]+)"#
        let explicitLookup = #"(?:localized:\s*|(?:NSLocalizedString|LocalizedStringKey|LocalizedStringResource|Text|Button|Label|Toggle|Picker|Menu|Link|Section|Window|TextField|LabeledContent|\.help|\.alert|\.confirmationDialog|\.navigationTitle|\.accessibilityLabel)\(\s*)("[\w]+(?:\.[\w]+)+)"#
        // Interpolated names use one format field per argument. Swift selects the field's type.
        let interpolation = #"(?: \\\((?:[^()"\n]|\([^()\n]*\)|"[^"\n]*")*\))*"#
        let regex = try NSRegularExpression(pattern: "(?:\(namespacedLiteral)|\(explicitLookup))(\(interpolation))\"")
        let settingPreference = #"^static let \w+\s*=\s*"settings\.[A-Za-z]+"$"#
        let sources = try FileManager.default.contentsOfDirectory(at: sourceDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        try #require(!sources.isEmpty)

        var missing: Set<String> = []
        for source in sources {
            let contents = try String(contentsOf: source, encoding: .utf8)
            let code = contents.split(separator: "\n").filter { line in
                let statement = line.trimmingCharacters(in: .whitespaces)
                let isSettingPreference = source.lastPathComponent == "SettingsStore.swift"
                    && statement.range(of: settingPreference, options: .regularExpression) != nil
                return !statement.hasPrefix("//") && !statement.hasPrefix("static let gridKey =")
                    && !isSettingPreference
            }.joined(separator: "\n")

            for match in regex.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                let keyGroup = match.range(at: 1).location == NSNotFound ? 2 : 1
                guard let keyRange = Range(match.range(at: keyGroup), in: code),
                      let arguments = Range(match.range(at: 3), in: code) else { continue }
                let key = String(code[keyRange].dropFirst())
                guard key != "templates.json" else { continue }
                let count = code[arguments].components(separatedBy: #" \("#).count - 1
                let found = count == 0 ? sharedKeys.contains(key) : sharedKeys.contains { candidate in
                    let fields = candidate.split(separator: " ")
                    return fields.first == Substring(key) && fields.count == count + 1
                        && fields.dropFirst().allSatisfy { $0.hasPrefix("%") }
                }
                if !found {
                    missing.insert("\(source.lastPathComponent): \(key)")
                }
            }
        }

        for category in InstrumentList.categories {
            let key = "instrument.category.\(category.replacingOccurrences(of: " ", with: "_"))"
            if !sharedKeys.contains(key) {
                missing.insert("InstrumentList.swift: \(key)")
            }
        }
        #expect(missing.isEmpty, "Keys missing from one or both catalogs: \(missing.sorted())")
    }

    private var sourceDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Impromptu", isDirectory: true)
    }

    private func catalog(_ language: String) throws -> [String: String] {
        let url = sourceDirectory.appendingPathComponent("Resources/\(language).lproj/Localizable.strings")
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let values = try #require(plist as? [String: String])
        try #require(!values.isEmpty)
        return values
    }
}
