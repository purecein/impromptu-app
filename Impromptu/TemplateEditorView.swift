import AppKit
import SwiftUI

struct TemplateEditorView: View {
    @Environment(TemplateManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @State private var state: TemplateEditorState
    @State private var prompt: Prompt?

    private enum Prompt {
        case discard, delete, saveError, defaultError, deleteError

        var title: LocalizedStringKey {
            switch self {
            case .discard: "templates.discard.title"
            case .delete: "templates.delete.title"
            case .saveError: "templates.save.error"
            case .defaultError: "templates.default.error"
            case .deleteError: "templates.delete.error"
            }
        }
    }

    init(template: Template) {
        _state = State(initialValue: TemplateEditorState(template))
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
                    Picker("templates.soundfont", selection: .constant("builtin:dls")) {
                        Text("templates.soundfont.dls").tag("builtin:dls")
                    }
                    .labelsHidden()
                }
                row("templates.preset") { presetMenu }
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
        .onExitCommand(perform: requestClose)
        .background(TemplateSheetCloseObserver(onClose: requestClose))
        .alert(Text(prompt?.title ?? ""), isPresented: Binding(
            get: { prompt != nil },
            set: { if !$0 { prompt = nil } }
        ), presenting: prompt) { prompt in
            switch prompt {
            case .discard:
                Button("templates.keep_editing", role: .cancel) {}
                Button("templates.discard", role: .destructive) { dismiss() }
            case .delete:
                Button("templates.cancel", role: .cancel) {}
                Button("templates.delete", role: .destructive, action: deleteTemplate)
            case .saveError, .defaultError, .deleteError:
                Button("templates.ok", role: .cancel) {}
            }
        } message: { prompt in
            switch prompt {
            case .discard: Text("templates.discard.message")
            case .delete: Text("templates.delete.message \(state.original.template.name)")
            case .defaultError: Text("templates.default.error.message")
            case .saveError, .deleteError: Text("templates.storage.error.message")
            }
        }
    }

    private var presetMenu: some View {
        let preset = state.draft.template.tracks.first?.preset
        return Menu {
            ForEach(InstrumentList.categories, id: \.self) { category in
                Menu(InstrumentList.localizedCategory(category)) {
                    ForEach(InstrumentList.instruments(in: category)) { instrument in
                        Button {
                            selectPreset(instrument)
                        } label: {
                            if preset?.program == instrument.id {
                                Label(instrument.name, systemImage: "checkmark")
                            } else {
                                Text(instrument.name)
                            }
                        }
                    }
                }
            }
        } label: {
            Text(preset?.name ?? "").frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.borderedButton)
        .menuIndicator(.visible)
        .accessibilityLabel(Text("templates.preset"))
        .accessibilityValue(Text(preset?.name ?? ""))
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

    private func selectPreset(_ instrument: Instrument) {
        guard !state.draft.template.tracks.isEmpty else { return }
        state.draft.template.tracks[0].preset = PresetRef(
            fontId: "builtin:dls", bank: 0, program: instrument.id, name: instrument.name
        )
    }

    private func requestClose() {
        guard prompt == nil else { return }
        if state.hasChanges {
            prompt = .discard
        } else {
            dismiss()
        }
    }

    private func saveTemplate() {
        guard let template = state.draft.validatedTemplate(in: manager.templates) else { return }
        let shouldBecomeDefault = template.isDefault && !isDefault
        do {
            try manager.save(template)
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
        dismiss()
    }

    private func deleteTemplate() {
        guard let storedTemplate, !storedTemplate.isDefault else { return }
        do {
            try manager.delete(storedTemplate.id)
            dismiss()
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
