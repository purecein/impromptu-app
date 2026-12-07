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
