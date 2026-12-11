import AppKit
import SwiftUI

struct TemplateEditorView: View {
    @Environment(TemplateManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @State private var state: TemplateEditorState
    @State private var prompt: Prompt?
    @State private var previewID = UUID()

    private enum Prompt {
        case discard, delete, saveError, defaultError, deleteError
        case editConflict(Template?)

        var title: LocalizedStringKey {
            switch self {
            case .discard: "templates.discard.title"
            case .delete: "templates.delete.title"
            case .saveError: "templates.save.error"
            case .defaultError: "templates.default.error"
            case .deleteError: "templates.delete.error"
            case .editConflict: "templates.edit.conflict.title"
            }
        }
    }

    init(template: Template, isNew: Bool = false) {
        _state = State(initialValue: TemplateEditorState(template, isNew: isNew))
    }

    private var storedTemplate: Template? {
        manager.templates.first { $0.id == state.draft.template.id }
    }

    private var isDefault: Bool { storedTemplate?.isDefault == true }

    private var nameWarning: LocalizedStringKey? {
        switch TemplateInputValidation.nameError(state.draft.template.name, excluding: state.draft.template.id, in: manager.templates) {
        case .empty: "templates.validation.name.empty"
        case .duplicate: "templates.validation.name.duplicate"
        case nil: nil
        }
    }

    var body: some View {
        @Bindable var state = state
        let presetWarning = self.presetWarning

        VStack(spacing: 0) {
            Text("templates.editor.title \(state.original.template.name)")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .padding(.bottom, 16)

            VStack(alignment: .leading, spacing: 10) {
                row("templates.name") {
                    TextField("templates.name", text: $state.draft.template.name).labelsHidden()
                    if let nameWarning { warning(nameWarning) }
                }
                row("templates.bpm") {
                    HStack(spacing: 16) {
                        numberField("templates.bpm", text: $state.draft.bpm, width: 64)
                        Toggle("templates.free_tempo", isOn: $state.draft.template.tempo.isFreeTempo)
                            .toggleStyle(.checkbox)
                    }
                    if TemplateInputValidation.bpm(state.draft.bpm) == nil {
                        warning("templates.validation.bpm")
                    }
                }
                row("templates.time_signature") {
                    HStack(spacing: 8) {
                        numberField("templates.time_signature.numerator", text: $state.draft.numerator, width: 40)
                        Text(verbatim: "/")
                        numberField("templates.time_signature.denominator", text: $state.draft.denominator, width: 40)
                    }
                    if TemplateInputValidation.numerator(state.draft.numerator) == nil {
                        warning("templates.validation.numerator")
                    }
                    if TemplateInputValidation.denominator(state.draft.denominator) == nil {
                        warning("templates.validation.denominator")
                    }
                }
                row("templates.metronome") {
                    Picker("templates.metronome", selection: $state.draft.metronomeEnabled) {
                        Text("templates.on").tag(true)
                        Text("templates.off").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    .labelsHidden()
                    .disabled(state.draft.template.tempo.isFreeTempo)
                }
                row("templates.live_score") {
                    Picker("templates.live_score", selection: $state.draft.template.liveScoreMode) {
                        Text("templates.off").tag(LiveScoreMode.off)
                        Text("templates.live_score.mini").tag(LiveScoreMode.mini)
                        Text("templates.live_score.full").tag(LiveScoreMode.full)
                    }
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    .labelsHidden()
                }
                row("templates.start_mode") {
                    Picker("templates.start_mode", selection: $state.draft.template.recordingStartMode) {
                        Text("templates.start_mode.immediate").tag(RecordingStartMode.immediate)
                        Text("templates.start_mode.first_note").tag(RecordingStartMode.firstNote)
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }

                HStack {
                    Text("templates.track").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Divider().frame(height: 1)
                }
                .padding(.top, 4)

                row("templates.soundfont") {
                    soundFontMenu(warning: presetWarning)
                    if presetWarning == .missingFile {
                        warning("templates.soundfont.fallback")
                    }
                }
                row("templates.preset") {
                    presetMenu(warning: presetWarning)
                    if presetWarning == .loadFailed {
                        warning("templates.preset.load_failed")
                    }
                    if preview?.isSessionActive == true {
                        Label("templates.preview.session_disabled", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 18)

            Divider()
            buttons
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
        }
        .frame(width: 520)
        .interactiveDismissDisabled()
        .onDisappear { preview?.close(editor: previewID) }
        .onExitCommand(perform: requestClose)
        .background(TemplateSheetCloseObserver(onClose: requestClose))
        .alert(Text(prompt?.title ?? ""), isPresented: Binding(
            get: { prompt != nil },
            set: { if !$0 { prompt = nil } }
        ), presenting: prompt) { prompt in
            switch prompt {
            case .discard:
                Button("templates.keep_editing", role: .cancel) {}
                Button("templates.discard", role: .destructive, action: closeEditor)
            case .delete:
                Button("templates.cancel", role: .cancel) {}
                Button("templates.delete", role: .destructive, action: deleteTemplate)
            case .editConflict(let current):
                Button("templates.cancel", role: .cancel) {}
                if current != nil {
                    Button("templates.edit.conflict.reload") {
                        guard let latest = storedTemplate else { return }
                        preview?.close(editor: previewID)
                        state.reload(latest)
                    }
                }
                Button("templates.edit.conflict.overwrite", role: .destructive) {
                    DispatchQueue.main.async { saveTemplate(replacing: current) }
                }
            case .saveError, .defaultError, .deleteError:
                Button("templates.ok", role: .cancel) {}
            }
        } message: { prompt in
            switch prompt {
            case .discard: Text("templates.discard.message")
            case .delete: Text("templates.delete.message \(state.original.template.name)")
            case .defaultError: Text("templates.default.error.message")
            case .saveError, .deleteError: Text("templates.storage.error.message")
            case .editConflict(let current):
                if current == nil {
                    Text("templates.edit.conflict.deleted")
                } else {
                    Text("templates.edit.conflict.message")
                }
            }
        }
    }

    private var preview: TemplatePresetPreview? { AppServices.editorPreview }

    private var fonts: [StudioSoundFont] { preview?.fonts.fonts ?? [.dls] }

    private var selectedFont: StudioSoundFont? {
        fonts.first { $0.id == state.draft.preset?.fontId }
    }

    private var presetWarning: TemplatePresetMenu.Warning? {
        guard let preset = state.draft.preset else { return nil }
        let resolution = preview?.fonts.resolve(preset) ?? SoundFontPresetResolver.resolve(preset, fonts: fonts)
        return TemplatePresetMenu.warning(resolution: resolution.status,
                                          preview: preview?.result(for: preset, editor: previewID))
    }

    private func soundFontMenu(warning: TemplatePresetMenu.Warning?) -> some View {
        let id = state.draft.preset?.fontId ?? StudioSoundFont.dlsID
        let title = warning == .missingFile
            ? String(localized: "templates.soundfont.missing \(id)")
            : selectedFont?.displayName ?? id
        return Menu {
            ForEach(fonts, id: \.path) { font in
                Button {
                    guard font.id != id, let preset = TemplatePresetMenu.firstPreset(in: font) else { return }
                    selectPreset(preset)
                } label: {
                    if font.id == id, warning != .missingFile {
                        Label(font.displayName, systemImage: "checkmark")
                            .labelStyle(.titleAndIcon)
                    } else {
                        Text(font.displayName)
                    }
                }
                .disabled(font.presets.isEmpty)
            }
        } label: {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderedButton)
        .menuIndicator(.visible)
        .menuOrder(.fixed)
        .accessibilityLabel(Text("templates.soundfont"))
        .accessibilityValue(Text(title))
    }

    @ViewBuilder
    private func presetMenu(warning: TemplatePresetMenu.Warning?) -> some View {
        let name = state.draft.preset?.name ?? ""
        if let selectedFont, warning != .missingFile {
            switch TemplatePresetMenu.make(for: selectedFont) {
            case .single(let entry):
                inactivePreset(entry.reference.name)
            case .gm(let categories, let additionalBanks):
                presetPopup(name) {
                    ForEach(categories, id: \.name) { category in
                        Menu(InstrumentList.localizedCategory(category.name)) {
                            presetEntries(category.entries)
                        }
                    }
                    if !additionalBanks.isEmpty {
                        Menu("templates.preset.additional_banks") {
                            ForEach(additionalBanks, id: \.number) { bank in
                                Menu("templates.preset.bank \(bank.number)") {
                                    presetEntries(bank.entries)
                                }
                            }
                        }
                    }
                }
            case .banks(let banks):
                if banks.isEmpty {
                    inactivePreset(name)
                } else {
                    presetPopup(name) {
                        ForEach(banks, id: \.number) { bank in
                            Section("templates.preset.bank \(bank.number)") {
                                presetEntries(bank.entries, showNumber: true)
                            }
                        }
                    }
                }
            }
        } else {
            inactivePreset(name)
        }
    }

    private func inactivePreset(_ name: String) -> some View {
        Text(name)
            .foregroundStyle(.secondary)
            .padding(.vertical, 3)
            .accessibilityLabel(Text("templates.preset"))
            .accessibilityValue(Text(name))
    }

    private func presetPopup<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        Menu(content: content) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderedButton)
        .menuIndicator(.visible)
        .menuOrder(.fixed)
        .accessibilityLabel(Text("templates.preset"))
        .accessibilityValue(Text(name))
    }

    private func presetEntries(_ entries: [TemplatePresetMenu.Entry], showNumber: Bool = false) -> some View {
        ForEach(entries.indices, id: \.self) { index in
            let entry = entries[index]
            let selected = state.draft.preset.map {
                $0.bank == entry.reference.bank && $0.program == entry.reference.program
            } ?? false
            Toggle(isOn: Binding(get: { selected }, set: { _ in selectPreset(entry.reference) })) {
                Text(entry.reference.name)
                if showNumber { Text(entry.number) }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("templates.make_default", action: state.requestDefault)
                .buttonStyle(.bordered)
                .disabled(isDefault || !state.canRequestDefault)

            Spacer()
            Button("templates.delete", role: .destructive) { prompt = .delete }
                .disabled(storedTemplate == nil || isDefault)
            Button("templates.cancel", action: requestClose)
                .keyboardShortcut(.cancelAction)
            Button("templates.save", action: saveTemplate)
                .keyboardShortcut(.defaultAction)
                .disabled(state.draft.validatedTemplate(in: manager.templates) == nil)
        }
    }

    private func row<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .frame(width: 92, alignment: .leading)
                .padding(.top, 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func numberField(_ title: LocalizedStringKey, text: Binding<String>, width: CGFloat) -> some View {
        TextField(title, text: text)
            .labelsHidden()
            .frame(width: width)
    }

    private func warning(_ message: LocalizedStringKey) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.orange)
    }

    private func selectPreset(_ preset: PresetRef) {
        state.draft.selectPreset(preset)
        preview?.select(preset, editor: previewID)
    }

    private func closeEditor() {
        preview?.close(editor: previewID)
        dismiss()
    }

    private func requestClose() {
        guard prompt == nil else { return }
        if state.hasChanges {
            prompt = .discard
        } else {
            closeEditor()
        }
    }

    private func saveTemplate() {
        saveTemplate(replacing: state.base)
    }

    private func saveTemplate(replacing expected: Template?) {
        guard let template = state.draft.validatedTemplate(in: manager.templates) else { return }
        let shouldBecomeDefault = template.isDefault && !state.original.template.isDefault && !isDefault
        do {
            if let preview {
                try preview.save { try manager.save(template, replacing: expected) }
            } else {
                try manager.save(template, replacing: expected)
            }
        } catch TemplateManager.StorageError.editConflict(let current) {
            prompt = .editConflict(current)
            return
        } catch {
            prompt = .saveError
            return
        }
        if shouldBecomeDefault {
            do {
                try manager.setDefault(template.id)
            } catch {
                var saved = template
                saved.isDefault = false
                state.recordSaveBeforeDefaultChange(saved)
                prompt = .defaultError
                return
            }
        }
        closeEditor()
    }

    private func deleteTemplate() {
        guard let storedTemplate, !storedTemplate.isDefault else { return }
        do {
            try manager.delete(storedTemplate.id)
            closeEditor()
        } catch {
            // SwiftUI dismisses the confirmation alert after its action completes.
            DispatchQueue.main.async { prompt = .deleteError }
        }
    }
}

private struct TemplateSheetCloseObserver: NSViewRepresentable {
    var onClose: () -> Void

    func makeNSView(context: Context) -> AttachmentView { AttachmentView() }

    func updateNSView(_ view: AttachmentView, context: Context) {
        view.onClose = onClose
        view.attachDelegates()
    }

    static func dismantleNSView(_ view: AttachmentView, coordinator: ()) {
        view.onClose = nil
        view.detachDelegates()
    }

    final class AttachmentView: NSView {
        var onClose: (() -> Void)?
        private var delegates: [CloseDelegate] = []
        private var eventMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                detachDelegates()
            } else {
                attachDelegates()
                // The parent may only be available once SwiftUI has attached the sheet.
                DispatchQueue.main.async { [weak self] in self?.attachDelegates() }
            }
        }

        func attachDelegates() {
            guard let window, let onClose else { return }
            for target in [window, window.sheetParent].compactMap({ $0 }) {
                if let delegate = delegates.first(where: { $0.window === target }) {
                    delegate.onClose = onClose
                } else {
                    let delegate = CloseDelegate(window: target, onClose: onClose)
                    delegates.append(delegate)
                    target.delegate = delegate
                }
            }
            if eventMonitor == nil {
                eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, self.delegates.contains(where: { $0.window != nil && $0.window === event.window }),
                          event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                          event.charactersIgnoringModifiers?.lowercased() == "w" else { return event }
                    self.onClose?()
                    return nil
                }
            }
        }

        func detachDelegates() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
            for delegate in delegates where delegate.window?.delegate === delegate {
                delegate.window?.delegate = delegate.previous
            }
            delegates.removeAll()
        }
    }

    private final class CloseDelegate: NSObject, NSWindowDelegate {
        weak var window: NSWindow?
        weak var previous: (any NSWindowDelegate)?
        var onClose: () -> Void

        init(window: NSWindow, onClose: @escaping () -> Void) {
            self.window = window
            self.previous = window.delegate
            self.onClose = onClose
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            DispatchQueue.main.async { [weak self] in self?.onClose() }
            return false
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || previous?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if previous?.responds(to: selector) == true { return previous }
            return super.forwardingTarget(for: selector)
        }
    }
}
