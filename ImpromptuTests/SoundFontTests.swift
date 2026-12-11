import Foundation
import Testing
@testable import Impromptu

struct SoundFontTests {
    @Test @MainActor func rescanPreservesAuditionUntilCloseOrFileRemoval() async throws {
        try await withDirectory { directory in
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let canonicalFile = directory.appendingPathComponent("Canonical.sf2")
            let auditionFile = directory.appendingPathComponent("Audition.sf2")
            try soundFont([.init(bank: 0, program: 1, name: "Canonical")]).write(to: canonicalFile)
            try soundFont([.init(bank: 0, program: 2, name: "Audition")]).write(to: auditionFile)
            let fonts = SoundFontManager(defaults: defaults, defaultFolder: directory)
            await fonts.rescan().value

            let manager = TemplateManager(storageDirectory: directory, userDefaults: defaults)
            var template = manager.getDefault()
            let canonical = PresetRef(fontId: "Canonical", bank: 0, program: 1, name: "Canonical")
            let audition = PresetRef(fontId: "Audition", bank: 0, program: 2, name: "Audition")
            template.tracks[0].preset = canonical
            try manager.save(template)
            var loads: [ResolvedSoundFontPreset] = []
            let preview = TemplatePresetPreview(fonts: fonts) { preset in
                loads.append(preset)
                return .loaded(preset)
            }
            let store = RecordingStore(templateManager: manager, saveDirectory: directory, saveMode: .dialog,
                                       resolvePreset: fonts.resolve, applyLivePreset: preview.applyCanonical)
            preview.attach(to: store)
            fonts.onScanCompleted = { [weak store] in
                guard let store else { return }
                AppServices.refreshPresetAfterSoundFontScan(store: store, lastSamplerLoad: loads.last)
            }

            let editor = UUID()
            preview.select(audition, editor: editor)
            let count = loads.count
            await fonts.rescan().value
            #expect(loads.count == count)
            #expect(loads.last?.reference == audition)
            #expect(preview.result(for: audition, editor: editor)?.applied?.reference == audition)
            preview.close(editor: editor)
            #expect(loads.last?.reference == canonical)

            preview.select(audition, editor: editor)
            try FileManager.default.removeItem(at: auditionFile)
            await fonts.rescan().value
            #expect(loads.last?.reference == canonical)
            #expect(preview.result(for: audition, editor: editor) == nil)
        }
    }

    @Test @MainActor func rejectsMalformedChunksAndBoundsVisits() async throws {
        try await withDirectory { directory in
            let pdta = Data("pdta".utf8)
            let sfbk = Data("sfbk".utf8)
            let oversized = Data("phdr".utf8) + littleEndian(.max, count: 4)
            let empty = chunk("JUNK", Data())
            let oddWithoutPad = Data(chunk("JUNK", Data([1])).dropLast())
            let nonempty = chunk("JUNK", Data([1, 2]))
            let malformed = [
                chunk("LIST", pdta + oversized),
                (0..<10_001).reduce(into: Data()) { bytes, _ in bytes += empty },
                chunk("LIST", pdta + oddWithoutPad),
                (0..<10_001).reduce(into: Data()) { bytes, _ in bytes += nonempty },
                chunk("LIST", pdta + chunk("phdr", Data(repeating: 0, count: 38 * 65_537)))
            ]
            let file = directory.appendingPathComponent("Malformed.sf2")
            for (chunks, expected) in zip(malformed, [
                SF2PresetParser.ParseError.truncated, .emptyChunk, .truncated, .chunkLimit, .invalidPresetHeaders
            ]) {
                try chunk("RIFF", sfbk + chunks).write(to: file)
                let clock = ContinuousClock()
                let start = clock.now
                #expect(throws: expected) { try SF2PresetParser.parse(url: file) }
                #expect(clock.now - start < .seconds(2))
            }
        }
    }

    @Test @MainActor func cancelledTaskStopsParsing() async throws {
        try await withDirectory { directory in
            let file = directory.appendingPathComponent("Cancelled.sf2")
            try soundFont([.init(bank: 0, program: 0, name: "Piano")]).write(to: file)
            let task = Task.detached {
                withUnsafeCurrentTask { $0?.cancel() }
                return try SF2PresetParser.parse(url: file)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    @Test @MainActor func scansOnlyTopLevelSF2AndCountsMalformedFiles() async throws {
        try await withDirectory { directory in
            let suite = UUID().uuidString
            let settings = try #require(UserDefaults(suiteName: suite))
            defer { settings.removePersistentDomain(forName: suite) }
            let generatedDefault = directory.appendingPathComponent("Default")
            let manager = SoundFontManager(defaults: settings, defaultFolder: generatedDefault)
            await manager.rescan().value
            #expect(FileManager.default.fileExists(atPath: generatedDefault.path))
            #expect(!manager.isFolderMissing)
            #expect(manager.fonts.map(\.id) == ["builtin:dls"])

            let gm = (0..<128).map { SoundFontPreset(bank: 0, program: $0, name: "GM \($0)") }
            let extra = SoundFontPreset(bank: 3, program: 9, name: "Extra")
            let drums = SoundFontPreset(bank: 128, program: 0, name: "Drums")
            let valid = soundFont(gm + [extra, drums])
            let custom = directory.appendingPathComponent("Custom")
            try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
            try valid.write(to: custom.appendingPathComponent("Full.SF2"))
            try soundFont(Array(gm.dropLast()) + [extra]).write(to: custom.appendingPathComponent("Partial.sf2"))
            try Data(valid.dropLast()).write(to: custom.appendingPathComponent("Truncated.sf2"))
            try Data("NOT RIFF FILE".utf8).write(to: custom.appendingPathComponent("Wrong.sf2"))
            try chunk("RIFF", Data("sfbk".utf8)).write(to: custom.appendingPathComponent("NoHeader.sf2"))
            try valid.write(to: custom.appendingPathComponent("Ignored.txt"))
            let subfolder = custom.appendingPathComponent("Nested.sf2")
            try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
            try valid.write(to: subfolder.appendingPathComponent("Ignored.sf2"))

            let scan = manager.changeFolder(to: custom)
            #expect(manager.isScanning)
            #expect(settings.string(forKey: "soundFontFolder") == custom.path)
            await scan.value

            #expect(manager.folder.path == custom.path)
            #expect(!manager.isFolderMissing)
            #expect(!manager.isScanning)
            #expect(manager.fonts.map(\.id) == ["builtin:dls", "Full", "Partial"])
            let builtin = try #require(manager.fonts.first)
            let full = try #require(manager.fonts.first { $0.id == "Full" })
            let partial = try #require(manager.fonts.first { $0.id == "Partial" })
            #expect(builtin.source == .builtin)
            #expect(builtin.presets.count == 128)
            #expect(full.source == .folder)
            #expect(full.presets == gm + [extra])
            #expect(full.isGMLayout)
            #expect(!partial.isGMLayout)
            #expect(manager.unreadableFileCount == 3)
            #expect(full.fileSize == valid.count)
            let rows = manager.fonts.map(SoundFontSettingsRow.init(font:))
            let size = ByteCountFormatter.string(fromByteCount: Int64(valid.count), countStyle: .file)
            #expect(rows.first?.defaultBadge == String(localized: "settings.soundfont.default"))
            #expect(rows.first?.detail == String(localized: "settings.soundfont.gm"))
            #expect(rows.first?.file == nil)
            let fullRow = try #require(rows.dropFirst().first)
            #expect(fullRow.name == "Full")
            #expect(fullRow.detail == String(localized: "settings.soundfont.presets \(129) \(size)"))
            #expect(fullRow.defaultBadge == nil)
            #expect(fullRow.file == full.path)
            #expect(SoundFontSettingsRow.unreadableWarning(count: manager.unreadableFileCount)
                    == String(localized: "settings.soundfont.unreadable \(3)"))
            #expect(SoundFontSettingsRow.unreadableWarning(count: 0) == nil)
            let corrupt = PresetRef(fontId: "Wrong", bank: 7, program: 10, name: "Corrupt")
            #expect(manager.resolve(corrupt).status == .loadFailed)
            #expect(manager.resolve(corrupt).preset.program == 10)
        }
    }

    @Test @MainActor func missingCustomFolderFallsBackAndOnlyDefaultFolderIsRecreated() async throws {
        try await withDirectory { directory in
            let suite = UUID().uuidString
            let settings = try #require(UserDefaults(suiteName: suite))
            defer { settings.removePersistentDomain(forName: suite) }
            let generatedDefault = directory.appendingPathComponent("Default")
            let custom = directory.appendingPathComponent("Custom")
            try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
            try soundFont([.init(bank: 0, program: 0, name: "Piano")])
                .write(to: custom.appendingPathComponent("Test.sf2"))
            try Data().write(to: custom.appendingPathComponent("Broken.sf2"))
            let manager = SoundFontManager(defaults: settings, defaultFolder: generatedDefault)
            await manager.changeFolder(to: custom).value
            let request = PresetRef(fontId: "Test", bank: 0, program: 0, name: "Piano")
            #expect(manager.resolve(request).status == .normal)
            #expect(manager.unreadableFileCount == 1)

            try FileManager.default.removeItem(at: custom)
            await manager.rescan().value
            #expect(manager.isFolderMissing)
            #expect(manager.fonts == [.dls])
            #expect(manager.unreadableFileCount == 0)
            #expect(manager.resolve(request).status == .missingFile)
            #expect(!FileManager.default.fileExists(atPath: custom.path))
            #expect(!FileManager.default.fileExists(atPath: generatedDefault.path))

            await manager.changeFolder(to: generatedDefault).value
            #expect(!manager.isFolderMissing)
            #expect(manager.fonts == [.dls])
            var isDirectory: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: generatedDefault.path, isDirectory: &isDirectory))
            #expect(isDirectory.boolValue)
        }
    }

    @Test func soundFontSitesUseTheThreeConfiguredHTTPSURLs() {
        let urls = SoundFontSites.all.map(\.url)
        #expect(urls.map(\.absoluteString) == [
            "https://musical-artifacts.com/artifacts?formats=sf2",
            "https://musescore.org/en/handbook/3/soundfonts-and-sfz-files#list",
            "https://huggingface.co/datasets/projectlosangeles/soundfonts4u"
        ])
        #expect(urls.allSatisfy { $0.scheme == "https" && $0.host?.isEmpty == false })
    }

    @Test @MainActor func resolvesExactFirstMissingAndFailedLoad() async throws {
        try await withDirectory { directory in
            let exact = SoundFontPreset(bank: 3, program: 7, name: "Exact")
            let first = SoundFontPreset(bank: 0, program: 0, name: "First")
            let other = SoundFontPreset(bank: 2, program: 9, name: "Other")
            let file = directory.appendingPathComponent("Test.sf2")
            try soundFont([exact, first, other]).write(to: file)
            let font = StudioSoundFont(id: "Test", displayName: "Test", path: file, presets: [exact, first, other])
            let withoutZero = StudioSoundFont(id: font.id, displayName: font.displayName,
                                              path: file, presets: [exact, other])
            var request = PresetRef(fontId: font.id, bank: 3, program: 7, name: "Old name")
            let found = SoundFontPresetResolver.resolve(request, fonts: [font])
            #expect(found.preset == exact)
            #expect(found.path == file)
            #expect(found.status == .normal)

            request.program = 23
            let substitute = SoundFontPresetResolver.resolve(request, fonts: [font])
            #expect(substitute.preset == first)
            #expect(substitute.status == .normal)
            #expect(SoundFontPresetResolver.resolve(request, fonts: [withoutZero]).preset == other)
            #expect(SessionSummary.presetLine(for: substitute) == "Test · First")

            var loadedDLS: ResolvedSoundFontPreset?
            let failed = SoundFontPresetResolver.load(substitute) { selected in
                #expect(selected.preset == first)
                throw CocoaError(.fileReadCorruptFile)
            } loadDLS: {
                loadedDLS = $0
            }
            let applied = try #require(failed.applied)
            #expect(applied == loadedDLS)
            #expect(failed.status == .loadFailed)
            #expect(applied.reference == PresetRef(fontId: "builtin:dls", bank: 0, program: 23, name: "Tango Accordion"))
            let display = "Test · Old name"
            #expect(SessionSummary.presetLine(for: failed) == String(localized: "studio.session.preset_load_failed \(display)"))

            try FileManager.default.removeItem(at: file)
            let missing = SoundFontPresetResolver.resolve(request, fonts: [font])
            #expect(missing.status == .missingFile)
            #expect(missing.reference == applied.reference)
            #expect(SessionSummary.presetLine(for: missing) == String(localized: "studio.session.preset_missing \(display)"))
        }
    }

    @Test(arguments: [false, true])
    @MainActor func dlsLoadFailureReportsUnappliedPreset(afterSF2Failure: Bool) {
        let request = PresetRef(fontId: afterSF2Failure ? "Test" : StudioSoundFont.dlsID,
                                bank: 2, program: 9, name: "Test")
        let selected = afterSF2Failure
            ? ResolvedSoundFontPreset(status: .normal, fontID: request.fontId, fontName: "Test",
                                      path: URL(fileURLWithPath: "/test.sf2"),
                                      preset: .init(bank: 2, program: 9, name: "Test"), requested: request)
            : SoundFontPresetResolver.dls(for: request)
        let failed = SoundFontPresetResolver.load(selected) { _ in
            #expect(afterSF2Failure)
            throw CocoaError(.fileReadCorruptFile)
        } loadDLS: {
            #expect($0.fontID == StudioSoundFont.dlsID)
            #expect($0.preset.program == request.program)
            throw CocoaError(.fileReadCorruptFile)
        }
        #expect(failed == .failed(request))
        #expect(failed.applied == nil)
        #expect(failed.status == .loadFailed)
        let fallback = SoundFontPresetResolver.dls(for: request, status: .loadFailed)
        let line = SessionSummary.presetLine(for: failed)
        #expect(line.hasPrefix("⚠"))
        #expect(line != SessionSummary.presetLine(for: fallback))
    }

    @Test @MainActor func noteReachesLiveOutputAndCaptureDuringBlockedPresetLoad() async throws {
        try await withDirectory { directory in
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let manager = TemplateManager(storageDirectory: directory, userDefaults: defaults)
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            try manager.save(template)
            weak var input: RecordingStore?
            let store = RecordingStore(templateManager: manager, saveDirectory: directory, saveMode: .auto,
                                       applyLivePreset: { selected in
                if let input {
                    let played = DispatchSemaphore(value: 0)
                    let delivered = DispatchSemaphore(value: 0)
                    DispatchQueue.global().async {
                        input.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100),
                                         hostTime: 101, source: "Test") { event in
                            if case .noteOn(_, 60, 100) = event { played.signal() }
                        }
                        delivered.signal()
                    }
                    #expect(played.wait(timeout: .now() + .seconds(2)) == .success)
                    #expect(delivered.wait(timeout: .now() + .seconds(2)) == .success)
                    input.stopRecording(hostTime: 102)
                }
                return .loaded(selected)
            })
            input = store
            store.startRecording(hostTime: 100)
            template.tracks[0].preset.program = 9
            try manager.save(template)
            await drainMainQueue()
            #expect(store.session.state == .idle)
            #expect(store.items.count == 1)
            let recording = try MIDIFileReader.parse(url: try #require(store.items.first?.savedURLs.first))
            #expect(recording.instrumentName == "Glockenspiel")
            #expect(recording.tickEvents.contains { if case .noteOn(_, 60, 100) = $0.event { true } else { false } })
        }
    }

    @Test(arguments: [false, true])
    @MainActor func waitingStopSurvivesImmediateTemplateSwitch(duringLoad: Bool) async throws {
        try await withDirectory { directory in
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let manager = TemplateManager(storageDirectory: directory, userDefaults: defaults)
            var template = manager.getDefault()
            template.recordingStartMode = .firstNote
            try manager.save(template)
            weak var input: RecordingStore?
            let sendStop: (RecordingStore) -> Void = { store in
                let delivered = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    // This packet was timestamped while waiting, even if delivered during the load.
                    store.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 127),
                                      hostTime: 101, source: "Test")
                    delivered.signal()
                }
                #expect(delivered.wait(timeout: .now() + .seconds(2)) == .success)
            }
            let store = RecordingStore(templateManager: manager, saveDirectory: directory,
                                       resolvePreset: { requested in
                if !duringLoad, let input { sendStop(input) }
                return SoundFontPresetResolver.dls(for: requested)
            }, applyLivePreset: { selected in
                if duringLoad, let input { sendStop(input) }
                return .loaded(selected)
            })
            input = store
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil,
                                    triggers: ["Test": .init(stop: .init(kind: .cc, number: 24))])
            store.startRecording(hostTime: 100)
            await drainMainQueue()
            #expect(store.session.state == .waitingForFirstNote)

            template.recordingStartMode = .immediate
            template.tracks[0].preset.program = 9
            try manager.save(template)
            await drainMainQueue()
            #expect(store.currentTemplate == template)
            #expect(store.session.state == .idle)
            #expect(store.activeRecordingID == nil)
            #expect(store.items.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    @MainActor func loadFailureCorrectsOnlyTakesStartedWithThatPreset(dlsFails: Bool) async throws {
        try await withDirectory { directory in
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let manager = TemplateManager(storageDirectory: directory, userDefaults: defaults)
            var template = manager.getDefault()
            template.recordingStartMode = .immediate
            try manager.save(template)
            let requested = PresetRef(fontId: "Test", bank: 7, program: 23, name: "Requested")
            let substitute = SoundFontPreset(bank: 2, program: 9, name: "Substitute")
            let file = directory.appendingPathComponent("Test.sf2")
            try soundFont([substitute]).write(to: file)
            let font = StudioSoundFont(id: "Test", displayName: "Test", path: file, presets: [substitute])
            weak var input: RecordingStore?
            let store = RecordingStore(templateManager: manager, saveDirectory: directory, saveMode: .auto,
                                       resolvePreset: { SoundFontPresetResolver.resolve($0, fonts: [font]) },
                                       applyLivePreset: { selected in
                guard let input else { return .loaded(selected) }
                return SoundFontPresetResolver.load(selected) { preset in
                    #expect(preset.preset == substitute)
                    let delivered = DispatchSemaphore(value: 0)
                    DispatchQueue.global().async {
                        input.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 127),
                                          hostTime: 110, source: "Test")
                        input.receiveMIDI(.noteOn(channel: 0, note: 61, velocity: 100),
                                          hostTime: 111, source: "Test")
                        input.receiveMIDI(.controlChange(channel: 0, controller: 25, value: 127),
                                          hostTime: 112, source: "Test")
                        input.receiveMIDI(.controlChange(channel: 0, controller: 24, value: 127),
                                          hostTime: 120, source: "Test")
                        input.receiveMIDI(.noteOn(channel: 0, note: 62, velocity: 100),
                                          hostTime: 121, source: "Test")
                        delivered.signal()
                    }
                    #expect(delivered.wait(timeout: .now() + .seconds(2)) == .success)
                    throw CocoaError(.fileReadCorruptFile)
                } loadDLS: { preset in
                    #expect(preset.preset.program == requested.program)
                    if dlsFails { throw CocoaError(.fileReadCorruptFile) }
                }
            })
            input = store
            store.updateMIDIRouting(disabledSources: [], learningTarget: nil, triggers: [
                "Test": .init(start: .init(kind: .cc, number: 24), stop: .init(kind: .cc, number: 25))
            ])
            store.startRecording(hostTime: 100)
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: 101, source: "Test")
            store.stopRecording(hostTime: 102)
            // Leave the first take pending while the new preset is installed, then finish two more takes.
            template.tracks[0].preset = requested
            try manager.save(template)
            await drainMainQueue()
            let previous = SoundFontPresetResolver.dls(for: Template.makeDefault().tracks[0].preset)
            let expected = dlsFails ? previous : SoundFontPresetResolver.dls(for: requested, status: .loadFailed)
            #expect(store.isRecording)
            #expect(store.livePreset?.status == .loadFailed)
            #expect(store.session.resolvedPreset == expected)
            store.stopRecording(hostTime: 122)
            await drainMainQueue()

            #expect(store.items.count == 3)
            for (item, preset) in zip(store.items, [expected, expected, previous]) {
                let recording = try MIDIFileReader.parse(url: try #require(item.savedURLs.first))
                #expect(SoundFontMIDIMetadata.decode(recording.soundFontTag) == preset.reference)
                #expect(recording.instrumentName == preset.preset.name)
                guard case .programChange(_, let program) = recording.tickEvents.first?.event else {
                    Issue.record("Expected initial Program Change")
                    continue
                }
                #expect(Int(program) == preset.preset.program)
            }
        }
    }

    @Test(arguments: ["SF2:GeneralUser GS", "DLS:System", "SF2:bank=1|program=10|name=Music Box"])
    func legacyAndMalformedMetadataUsesDLS(tag: String) throws {
        let data = MIDIFileWriter.buildSMFFromTicks(
            tickEvents: [.init(event: .programChange(channel: 0, program: 10), absoluteTick: 0)],
            ppqn: 480, bpm: 120, instrumentName: "Music Box", soundFontTag: tag
        )
        let parsed = try MIDIFileReader.parse(data: data)
        #expect(parsed.soundFontTag == tag)
        #expect(SoundFontMIDIMetadata.decode(parsed.soundFontTag) == nil)
        let restored = SoundFontMIDIMetadata.playbackReference(soundFontTag: parsed.soundFontTag,
                                                              instrumentName: parsed.instrumentName)
        #expect(restored == PresetRef(fontId: "builtin:dls", bank: 0, program: 10, name: "Music Box"))
        guard case .programChange(channel: 0, program: 10) = parsed.tickEvents.first?.event else {
            Issue.record("Expected the legacy program change")
            return
        }
    }

    @Test(arguments: [RecordingStartMode.immediate, .firstNote])
    @MainActor func recordsResolvedPresetAndPreservesMetadataWhenEditingBPM(mode: RecordingStartMode) async throws {
        try await withDirectory { directory in
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let manager = TemplateManager(storageDirectory: directory.appendingPathComponent("Templates"),
                                          userDefaults: defaults)
            let fontID = "Pipe|and=Equals"
            let actual = SoundFontPreset(bank: 2, program: 9, name: "Left|Right")
            let file = directory.appendingPathComponent(fontID + ".sf2")
            try soundFont([actual]).write(to: file)
            let font = StudioSoundFont(id: fontID, displayName: fontID, path: file, presets: [actual])
            var template = manager.getDefault()
            template.recordingStartMode = mode
            template.tracks[0].preset = .init(fontId: fontID, bank: 7, program: 51, name: "Replaced")
            try manager.save(template)

            var loadCount = 0
            let store = RecordingStore(templateManager: manager, saveDirectory: directory, saveMode: .auto,
                                       resolvePreset: { SoundFontPresetResolver.resolve($0, fonts: [font]) },
                                       applyLivePreset: {
                                           loadCount += 1
                                           return .loaded($0)
                                       })
            let now = mach_absolute_time()
            store.startRecording(hostTime: now)
            try FileManager.default.removeItem(at: file)
            store.refreshLivePreset()
            #expect(loadCount == 1)
            #expect(store.livePreset?.status == .normal)
            store.receiveMIDI(.controlChange(channel: 0, controller: 0, value: 121), hostTime: now + 1, source: "Test")
            store.receiveMIDI(.noteOn(channel: 0, note: 60, velocity: 100), hostTime: now + 2, source: "Test")
            store.receiveMIDI(.controlChange(channel: 0, controller: 32, value: 2), hostTime: now + 3, source: "Test")
            await drainMainQueue()
            #expect(store.session.resolvedPreset?.preset == actual)

            store.refreshLivePreset()
            #expect(loadCount == 1)
            #expect(store.livePreset?.status == .normal)
            #expect(store.session.resolvedPreset?.preset == actual)
            store.stopRecording(hostTime: now + 4)
            await drainMainQueue()
            #expect(loadCount == 2)
            #expect(store.livePreset?.status == .missingFile)

            let item = try #require(store.items.first)
            let url = try #require(item.savedURLs.first)
            let original = try MIDIFileReader.parse(url: url)
            #expect(original.ppqn == 480)
            #expect(original.trackName == actual.name)
            #expect(original.instrumentName == actual.name)
            #expect(original.soundFontTag == "SF2:bank=2|program=9|name=Left/Right|id=Pipe|and=Equals")
            let restored = SoundFontMIDIMetadata.playbackReference(soundFontTag: original.soundFontTag,
                                                                  instrumentName: original.instrumentName)
            #expect(restored == PresetRef(fontId: fontID, bank: 2, program: 9, name: "Left/Right"))
            let programs = original.tickEvents.compactMap { event -> UInt8? in
                if case .programChange(_, let program) = event.event { return program }
                return nil
            }
            #expect(programs == [9])
            #expect(!original.tickEvents.contains { event in
                if case .controlChange(_, let controller, _) = event.event { return controller == 0 || controller == 32 }
                return false
            })

            store.editBPM(itemID: item.id, newBPM: 104)
            let edited = try MIDIFileReader.parse(url: url)
            #expect(edited.bpm == 104)
            #expect(edited.trackName == original.trackName)
            #expect(edited.instrumentName == original.instrumentName)
            #expect(edited.soundFontTag == original.soundFontTag)
        }
    }

    @MainActor
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor
    private func withDirectory(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    private func soundFont(_ presets: [SoundFontPreset]) -> Data {
        var records = Data()
        for preset in presets + [.init(bank: 0, program: 0, name: "EOP")] {
            let name = Data(preset.name.utf8.prefix(20))
            records += name + Data(repeating: 0, count: 20 - name.count)
            records += littleEndian(UInt32(preset.program), count: 2)
            records += littleEndian(UInt32(preset.bank), count: 2)
            records += Data(repeating: 0, count: 14)
        }
        let samples = chunk("LIST", Data("sdta".utf8) + chunk("smpl", Data([1, 2, 3])))
        let presets = chunk("LIST", Data("pdta".utf8) + chunk("phdr", records))
        return chunk("RIFF", Data("sfbk".utf8) + samples + presets)
    }

    private func chunk(_ id: String, _ body: Data) -> Data {
        Data(id.utf8) + littleEndian(UInt32(body.count), count: 4) + body + Data(repeating: 0, count: body.count % 2)
    }

    private func littleEndian(_ value: UInt32, count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }
}
