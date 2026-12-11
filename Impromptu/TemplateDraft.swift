import Foundation
import Observation

enum TemplateInputValidation {
    enum NameError: Equatable {
        case empty, duplicate
    }

    static func trimmedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func nameError(_ name: String, excluding id: UUID, in templates: [Template]) -> NameError? {
        let name = trimmedName(name)
        if name.isEmpty { return .empty }
        return templates.contains { $0.id != id && trimmedName($0.name) == name } ? .duplicate : nil
    }

    static func numerator(_ input: String) -> Int? {
        guard let value = integer(input), (1...32).contains(value) else { return nil }
        return value
    }

    static func denominator(_ input: String) -> Int? {
        guard let value = integer(input), [2, 4, 8, 16].contains(value) else { return nil }
        return value
    }

    static func bpm(_ input: String) -> Int? {
        guard let value = integer(input), (40...240).contains(value) else { return nil }
        return value
    }

    static func newName(base: String, in templates: [Template]) -> String {
        let names = Set(templates.map { trimmedName($0.name) })
        var candidate = base
        var suffix = 2
        while names.contains(candidate) {
            candidate = "\(base) \(suffix)"
            suffix += 1
        }
        return candidate
    }

    private static func integer(_ input: String) -> Int? {
        Int(input.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

struct TemplateDraft: Equatable {
    var template: Template
    var bpm: String
    var numerator: String
    var denominator: String

    init(_ template: Template) {
        self.template = template
        bpm = String(template.tempo.bpm)
        numerator = String(template.timeSignature.numerator)
        denominator = String(template.timeSignature.denominator)
    }

    var preset: PresetRef? {
        template.tracks.first?.preset
    }

    mutating func selectPreset(_ preset: PresetRef) {
        guard !template.tracks.isEmpty else { return }
        template.tracks[0].preset = preset
    }

    static func newTemplate(from source: Template, name: String) -> Template {
        var template = source
        template.id = UUID()
        template.name = name
        template.isDefault = false
        for index in template.tracks.indices { template.tracks[index].id = UUID() }
        return template
    }

    var metronomeEnabled: Bool {
        get { !template.tempo.isFreeTempo && template.metronomeEnabled }
        set {
            // Keep the last editable setting while free tempo forces the metronome off.
            if !template.tempo.isFreeTempo { template.metronomeEnabled = newValue }
        }
    }

    func validatedTemplate(in templates: [Template]) -> Template? {
        guard TemplateInputValidation.nameError(template.name, excluding: template.id, in: templates) == nil,
              let bpm = TemplateInputValidation.bpm(bpm),
              let numerator = TemplateInputValidation.numerator(numerator),
              let denominator = TemplateInputValidation.denominator(denominator) else { return nil }
        var result = template
        result.name = TemplateInputValidation.trimmedName(result.name)
        result.tempo.bpm = bpm
        result.timeSignature = TimeSignature(numerator: numerator, denominator: denominator)
        result.metronomeEnabled = metronomeEnabled
        return result
    }
}

@Observable
final class TemplateEditorState {
    private(set) var original: TemplateDraft
    private(set) var base: Template?
    var draft: TemplateDraft

    init(_ template: Template, isNew: Bool = false) {
        let initial = TemplateDraft(template)
        original = initial
        base = isNew ? nil : template
        draft = initial
    }

    var hasChanges: Bool { draft != original }
    var canRequestDefault: Bool { !original.template.isDefault && !draft.template.isDefault }

    func requestDefault() {
        guard canRequestDefault else { return }
        draft.template.isDefault = true
    }

    func recordSaveBeforeDefaultChange(_ saved: Template) {
        reload(saved)
        draft.template.isDefault = true
    }

    func reload(_ saved: Template) {
        base = saved
        original = TemplateDraft(saved)
        draft = original
    }
}
