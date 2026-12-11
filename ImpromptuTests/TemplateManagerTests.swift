import Foundation
import Testing
@testable import Impromptu

@MainActor
struct TemplateManagerTests {
    @Test func firstLaunchCreatesDefault() throws {
        try withStore { store in
            let manager = store.makeManager()
            let template = try #require(manager.templates.first)
            let track = try #require(template.tracks.first)

            #expect(manager.templates.count == 1)
            #expect(template.name == "Default")
            #expect(template.isDefault)
            #expect(template.tempo.bpm == 120)
            #expect(!template.tempo.isFreeTempo)
            #expect(template.timeSignature.numerator == 4)
            #expect(template.timeSignature.denominator == 4)
            #expect(!template.metronomeEnabled)
            #expect(template.recordingStartMode == .immediate)
            #expect(template.liveScoreMode == .off)
            #expect(template.tracks.count == 1)
            #expect(track.name == "Piano")
            #expect(track.channel == 1)
            #expect(track.kind == .instrument)
            #expect(track.preset.fontId == "builtin:dls")
            #expect(track.preset.bank == 0)
            #expect(track.preset.program == 0)
            #expect(track.preset.name == "Acoustic Grand Piano")
            #expect(store.defaultID == template.id)
            #expect(try store.readJSON() == [template])
        }
    }

    @Test func reloadPreservesAllFieldsAndCreationOrder() throws {
        try withStore { store in
            let manager = store.makeManager()
            let original = manager.getDefault()
            var jazz = makeTemplate("Jazz")
            var ambient = makeTemplate("Ambient")
            ambient.liveScoreMode = .full
            try manager.save(jazz)
            try manager.save(ambient)
            jazz.tempo.bpm = 155
            try manager.save(jazz)
            try manager.setDefault(ambient.id)
            ambient.isDefault = true
            var piano = original
            piano.isDefault = false

            let reloaded = store.makeManager()
            #expect(reloaded.templates == [piano, jazz, ambient])
            #expect(reloaded.getDefault() == ambient)
            #expect(store.defaultID == ambient.id)
        }
    }

    @Test func staleEditorSavePreservesFirstSaveUntilExplicitOverwrite() throws {
        try withStore { store in
            let manager = store.makeManager()
            let studio = TemplateEditorState(manager.getDefault())
            let settings = TemplateEditorState(manager.getDefault())
            studio.draft.bpm = "90"
            settings.draft.numerator = "3"

            let first = try #require(studio.draft.validatedTemplate(in: manager.templates))
            let second = try #require(settings.draft.validatedTemplate(in: manager.templates))
            try manager.save(first, replacing: studio.base)
            #expect(throws: TemplateManager.StorageError.editConflict(first)) {
                try manager.save(second, replacing: settings.base)
            }
            #expect(manager.getDefault() == first)
            #expect(try store.readJSON() == [first])

            var newer = first
            newer.tempo.bpm = 100
            try manager.save(newer, replacing: first)
            #expect(throws: TemplateManager.StorageError.editConflict(newer)) {
                try manager.save(second, replacing: first)
            }
            try manager.save(second, replacing: newer)
            #expect(try store.readJSON() == [second])

            studio.reload(manager.getDefault())
            #expect(studio.base == second)
            #expect(!studio.hasChanges)
        }
    }

    @Test func loadRepairsInvalidMetersAndTemposOnlyInMemory() throws {
        try withStore { store in
            var stored = [
                makeTemplate("Zero denominator"), makeTemplate("Zero numerator"),
                makeTemplate("High numerator"), makeTemplate("Whole-note meter")
            ]
            stored[0].timeSignature = TimeSignature(numerator: 4, denominator: 0)
            stored[1].timeSignature = TimeSignature(numerator: 0, denominator: 4)
            stored[2].timeSignature = TimeSignature(numerator: 33, denominator: 16)
            stored[3].timeSignature = TimeSignature(numerator: 1, denominator: 1)
            stored[0].tempo.bpm = 0
            stored[2].tempo.bpm = 241
            try store.writeJSON(stored)
            let original = try Data(contentsOf: store.file)
            store.setDefaultID(stored[1].id)

            let manager = store.makeManager()
            #expect(manager.templates.map(\.id) == stored.map(\.id))
            #expect(manager.templates.map(\.timeSignature) == [
                MIDIFileWriter.commonTime, MIDIFileWriter.commonTime, stored[2].timeSignature, stored[3].timeSignature
            ])
            #expect(manager.templates.map { $0.tempo.bpm } == [40, 97, 240, 97])
            #expect(manager.templates.allSatisfy { $0.tempo.isFreeTempo })
            #expect(manager.getDefault().id == stored[1].id)
            #expect(try Data(contentsOf: store.file) == original)

            var edited = manager.templates[0]
            edited.name = "Edited"
            try manager.save(edited)
            #expect(try store.readJSON() == manager.templates)
        }
    }

    @Test func cannotDeleteDefaultAndCanDeleteFormerDefault() throws {
        try withStore { store in
            let manager = store.makeManager()
            let original = manager.getDefault()
            let replacement = makeTemplate("Replacement")
            try manager.save(replacement)
            let before = try Data(contentsOf: store.file)

            #expect(throws: TemplateManager.StorageError.cannotDeleteDefault) {
                try manager.delete(original.id)
            }
            #expect(try Data(contentsOf: store.file) == before)
            #expect(manager.getDefault() == original)
            #expect(store.defaultID == original.id)

            try manager.setDefault(replacement.id)
            #expect(manager.templates.filter(\.isDefault).map(\.id) == [replacement.id])
            #expect(store.defaultID == replacement.id)
            #expect(try store.readJSON() == manager.templates)

            try manager.delete(original.id)
            #expect(manager.templates.map(\.id) == [replacement.id])
            #expect(store.makeManager().getDefault().id == replacement.id)
        }
    }

    @Test func repairPrefersValidStoredID() throws {
        try withStore { store in
            let first = Template.makeDefault()
            let anotherDefault = Template.makeDefault()
            let preferred = makeTemplate("Preferred")
            try store.writeJSON([first, anotherDefault, preferred])
            store.setDefaultID(preferred.id)
            try expectRepair(store, order: [first.id, anotherDefault.id, preferred.id], defaultID: preferred.id)
        }
    }

    @Test func repairFallsBackToFirstMarkedTemplate() throws {
        try withStore { store in
            let first = makeTemplate("First")
            let firstMarked = Template.makeDefault()
            let secondMarked = Template.makeDefault()
            try store.writeJSON([first, firstMarked, secondMarked])
            store.setDefaultID(UUID())
            try expectRepair(store, order: [first.id, firstMarked.id, secondMarked.id], defaultID: firstMarked.id)
        }
    }

    @Test func repairFallsBackToFirstTemplateWithoutFlags() throws {
        try withStore { store in
            let first = makeTemplate("First")
            let second = makeTemplate("Second")
            try store.writeJSON([first, second])
            try expectRepair(store, order: [first.id, second.id], defaultID: first.id)
        }
    }

    @Test func emptyArrayCreatesDefault() throws {
        try withStore { store in
            try store.writeJSON([])
            let manager = store.makeManager()
            #expect(manager.templates.count == 1)
            #expect(manager.getDefault().name == "Default")
            #expect(manager.getDefault().isDefault)
            #expect(store.defaultID == manager.getDefault().id)
            #expect(try store.readJSON().isEmpty)
        }
    }

    @Test func duplicateCreatesNewIDsAndAppendsCopy() throws {
        try withStore { store in
            let manager = store.makeManager()
            var source = makeTemplate("Original")
            try manager.save(source)
            try manager.setDefault(source.id)
            source = manager.getDefault()

            let copy = try manager.duplicate(source.id)
            #expect(copy.id != source.id)
            #expect(copy.tracks[0].id != source.tracks[0].id)
            #expect(store.defaultID == source.id)
            var expected = source
            expected.id = copy.id
            expected.tracks[0].id = copy.tracks[0].id
            expected.isDefault = false
            #expect(copy == expected)
            #expect(manager.templates.last == expected)
            #expect(try store.readJSON() == manager.templates)
        }
    }

    @Test func corruptFileIsPreservedAndDisablesWrites() throws {
        try withStore { store in
            let corrupt = Data("{ incomplete".utf8)
            try corrupt.write(to: store.file)
            let preferred = UUID()
            store.setDefaultID(preferred)
            let manager = store.makeManager()

            #expect(manager.templates.count == 1)
            #expect(manager.getDefault().name == "Default")
            #expect(manager.getDefault().id == preferred)
            #expect(store.defaultID == preferred)
            #expect(throws: TemplateManager.StorageError.unreadableFile) {
                try manager.save(makeTemplate("Unsaved"))
            }
            #expect(try Data(contentsOf: store.file) == corrupt)
        }
    }

    @Test func failedWriteKeepsPreviousInMemoryState() throws {
        try withStore { store in
            let manager = store.makeManager()
            let replacement = makeTemplate("Replacement")
            try manager.save(replacement)
            let previous = manager.templates
            let previousDefaultID = store.defaultID
            try FileManager.default.removeItem(at: store.file)
            try FileManager.default.createDirectory(at: store.file, withIntermediateDirectories: false)

            #expect(throws: (any Error).self) { try manager.setDefault(replacement.id) }
            #expect(manager.templates == previous)
            #expect(store.defaultID == previousDefaultID)
        }
    }

    @Test func rejectsTemplatesWithoutExactlyOneTrack() throws {
        try withStore { store in
            let manager = store.makeManager()
            var invalid = makeTemplate("Invalid")
            invalid.tracks = []
            let before = try Data(contentsOf: store.file)

            #expect(throws: TemplateManager.StorageError.invalidTrackCount(invalid.id)) {
                try manager.save(invalid)
            }
            #expect(try Data(contentsOf: store.file) == before)
        }
    }

    private func expectRepair(_ store: Store, order: [UUID], defaultID: UUID) throws {
        let original = try Data(contentsOf: store.file)
        let manager = store.makeManager()
        #expect(manager.templates.map(\.id) == order)
        #expect(manager.templates.filter(\.isDefault).map(\.id) == [defaultID])
        #expect(store.defaultID == defaultID)
        #expect(try Data(contentsOf: store.file) == original)
    }

    private func makeTemplate(_ name: String) -> Template {
        Template(
            name: name,
            isDefault: false,
            tempo: Tempo(bpm: 97, isFreeTempo: true),
            timeSignature: TimeSignature(numerator: 7, denominator: 8),
            metronomeEnabled: true,
            recordingStartMode: .firstNote,
            liveScoreMode: .mini,
            tracks: [TrackConfig(name: "Lead", channel: 16, kind: .instrument,
                                 preset: PresetRef(fontId: "Custom", bank: 7, program: 42, name: "Lead 1"))]
        )
    }

    private func withStore(_ body: (Store) throws -> Void) throws {
        let name = "net.ceinfactory.app.impromptu.tests.\(UUID())"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(Store(directory: directory, defaults: defaults))
    }

    private struct Store {
        let directory: URL
        let defaults: UserDefaults
        var file: URL { directory.appendingPathComponent("templates.json") }
        var defaultID: UUID? { defaults.string(forKey: "defaultTemplateId").flatMap(UUID.init(uuidString:)) }

        @MainActor
        func makeManager() -> TemplateManager {
            TemplateManager(storageDirectory: directory, userDefaults: defaults)
        }

        func setDefaultID(_ id: UUID) {
            defaults.set(id.uuidString, forKey: "defaultTemplateId")
        }

        func readJSON() throws -> [Template] {
            try JSONDecoder().decode([Template].self, from: Data(contentsOf: file))
        }

        func writeJSON(_ templates: [Template]) throws {
            try JSONEncoder().encode(templates).write(to: file, options: .atomic)
        }
    }
}
