import SwiftUI
import AppKit
import Combine

// MARK: - Section enum

fileprivate enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case midi      = "midi"
    case audio     = "audio"
    case save      = "save"
    case templates = "templates"
    case soundFont = "soundFont"
    case about     = "about"

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .midi:      return "settings.sidebar.midi"
        case .audio:     return "settings.sidebar.audio"
        case .save:      return "settings.sidebar.save"
        case .templates: return "settings.sidebar.templates"
        case .soundFont: return "settings.sidebar.soundfont"
        case .about:     return "settings.sidebar.about"
        }
    }

    var icon: String {
        switch self {
        case .midi:      return "pianokeys"
        case .audio:     return "speaker.wave.2"
        case .save:      return "folder"
        case .templates: return "list.bullet.rectangle"
        case .soundFont: return "music.note.list"
        case .about:     return "info.circle"
        }
    }
}

// MARK: - SettingsView

@Observable
final class SettingsNavigation {
    fileprivate var selectedSection: SettingsSection? = .midi

    func showTemplates() {
        selectedSection = .templates
    }
}

struct SettingsView: View {
    @EnvironmentObject var audioEngine: AudioEngine
    @EnvironmentObject var settings:    SettingsStore

    @Environment(SettingsNavigation.self) private var navigation
    @State private var portActivity = PortActivityMonitor()

    static func isLearnDisabled(session: TemplatePresetPreview?) -> Bool {
        session?.isSessionActive == true
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailView
        }
        .frame(minWidth: 650, minHeight: 450)
        .background(LearnWindowObserver(onClose: settings.cancelLearning))
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        @Bindable var navigation = navigation
        return List(SettingsSection.allCases, selection: $navigation.selectedSection) { section in
            Label(section.label, systemImage: section.icon)
                .tag(section)
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 150, ideal: 175, max: 210)
    }

    // MARK: - Detail router

    @ViewBuilder
    private var detailView: some View {
        switch navigation.selectedSection ?? .midi {
        case .midi:      midiSection
        case .audio:     audioSection
        case .save:      saveSection
        case .templates: TemplateSettingsView()
        case .soundFont:
            SoundFontSettingsView()
                .onAppear { audioEngine.onSoundFontSettingsAppeared?() }
        case .about:     aboutSection
        }
    }

    // MARK: - MIDI 섹션

    private var midiSection: some View {
        let learnDisabled = Self.isLearnDisabled(session: AppServices.editorPreview)
        return Form {
            Section("settings.midi.section.devices") {
                if portActivity.sources.isEmpty {
                    Text("settings.midi.no_device")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(portActivity.sources) { source in
                        deviceRow(
                            for: source.displayName,
                            isActive: portActivity.activeEndpoints.contains(source.id),
                            learnDisabled: learnDisabled
                        )
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { settings.playRecordingSound },
                    set: { settings.playRecordingSound = $0; settings.persist() }
                )) {
                    Label("settings.midi.sound_effect",
                          systemImage: "speaker.wave.2")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.sidebar.midi")
        .onAppear { portActivity.start() }
        .onDisappear {
            portActivity.stop()
            settings.cancelLearning()
        }
        .task {
            while !Task.isCancelled {
                portActivity.sample()
                try? await Task.sleep(for: .milliseconds(34))
            }
        }
    }

    @ViewBuilder
    private func deviceRow(for displayName: String, isActive: Bool, learnDisabled: Bool) -> some View {
        let key        = displayName
        let isEnabled  = settings.isSourceEnabled(key)
        let triggers   = settings.triggers(for: key)

        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: enabledBinding(for: key)) {
                HStack(spacing: 6) {
                    Image(systemName: isActive ? "circle.fill" : "circle")
                        .font(.system(size: 9))
                        .foregroundStyle(isActive ? Color.green : Color.secondary)
                        .accessibilityLabel(Text(isActive
                            ? "settings.midi.activity.receiving"
                            : "settings.midi.activity.idle"))
                    Text(displayName)
                }
            }
            .fontWeight(.medium)

            if isEnabled {
                TriggerRow(
                    label:      String(localized: "settings.midi.trigger.start"),
                    trigger:    triggers?.start,
                    isLearning: settings.isLearning(source: key, role: .start),
                    learnDisabled: learnDisabled,
                    onLearn:    { settings.startLearning(source: key, role: .start) },
                    onCancel:   { settings.cancelLearning() },
                    onClear:    { settings.clearTrigger(source: key, role: .start) }
                )
                .padding(.leading, 20)

                TriggerRow(
                    label:      String(localized: "settings.midi.trigger.stop"),
                    trigger:    triggers?.stop,
                    isLearning: settings.isLearning(source: key, role: .stop),
                    learnDisabled: learnDisabled,
                    onLearn:    { settings.startLearning(source: key, role: .stop) },
                    onCancel:   { settings.cancelLearning() },
                    onClear:    { settings.clearTrigger(source: key, role: .stop) }
                )
                .padding(.leading, 20)

                TriggerRow(
                    label:      String(localized: "settings.midi.trigger.bpm_knob"),
                    trigger:    triggers?.bpmKnobCC.map { .init(kind: .cc, number: $0) },
                    isLearning: settings.isLearning(source: key, role: .bpmKnob),
                    learnDisabled: learnDisabled,
                    onLearn:    { settings.startLearning(source: key, role: .bpmKnob) },
                    onCancel:   { settings.cancelLearning() },
                    onClear:    { settings.clearTrigger(source: key, role: .bpmKnob) },
                    unassignedLabel: "settings.midi.trigger.bpm_knob.unassigned"
                )
                .padding(.leading, 20)

                if let target = settings.learningTarget, target.sourceName == key {
                    let hint = learningHint(for: target.role, device: displayName)
                    Label(hint, systemImage: "waveform")
                        .foregroundStyle(.orange)
                        .font(.subheadline)
                        .padding(.leading, 20)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func learningHint(for role: SettingsStore.LearningTarget.Role, device: String) -> String {
        let roleName: String
        switch role {
        case .start: roleName = String(localized: "settings.midi.trigger.role.start")
        case .stop: roleName = String(localized: "settings.midi.trigger.role.stop")
        case .bpmKnob:
            return String(format: String(localized: "settings.midi.trigger.bpm_knob.learn_hint"), device)
        }
        return String(format: String(localized: "settings.midi.trigger.learn_hint"), device, roleName)
    }

    // MARK: - 오디오 섹션

    private var audioSection: some View {
        Form {
            Section("settings.audio.section.output") {
                Picker("settings.audio.output_device", selection: $settings.outputDeviceUID) {
                    Text("settings.audio.system_default").tag("")
                    ForEach(audioEngine.outputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                }
                .onChange(of: settings.outputDeviceUID) { _, uid in
                    if uid.isEmpty { audioEngine.resetOutputDevice() }
                    else           { audioEngine.setOutputDevice(uid: uid) }
                    settings.persist()
                }

                Slider(value: Binding(
                    get: { settings.metronomeVolume },
                    set: { volume in
                        settings.setMetronomeVolume(volume)
                        audioEngine.metronome.previewVolume()
                    }
                ), in: 0...1) {
                    Text("settings.audio.metronome_volume")
                } minimumValueLabel: {
                    Image(systemName: "speaker.wave.1").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3").accessibilityHidden(true)
                }
                Text("settings.audio.metronome_help")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.sidebar.audio")
    }

    // MARK: - 저장 섹션

    private var saveSection: some View {
        Form {
            Section {
                Picker("settings.save.mode", selection: $settings.saveMode) {
                    ForEach(SettingsStore.SaveMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: settings.saveMode) { settings.persist() }

                LabeledContent("settings.save.directory") {
                    HStack(spacing: 8) {
                        Text(settings.saveDirectory.path)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 260, alignment: .trailing)
                        Button("settings.save.change") { chooseSaveDirectory() }
                            .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.sidebar.save")
    }

    // MARK: - 정보 섹션

    private var aboutSection: some View {
        ScrollView {
            VStack(spacing: 0) {
                appHeader
                    .padding(.top, 36)
                    .padding(.bottom, 28)

                infoTable
                    .padding(.horizontal, 40)
                    .padding(.bottom, 36)
            }
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("settings.sidebar.about")
    }

    /// 앱 아이콘 + 이름 + 버전 헤더
    private var appHeader: some View {
        VStack(spacing: 10) {
            // 앱 아이콘 — Assets에서 AppIcon 로드, 없으면 시스템 폴백
            Group {
                if let url  = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                   let icon = NSImage(contentsOf: url) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else {
                    Image(systemName: "music.note")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 80, height: 80)

            Text("settings.about.app_name")
                .font(.system(size: 22, weight: .semibold))

            Text(verbatim: String(format: String(localized: "settings.about.version"), appVersion))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// 라벨 + 값 정보 테이블
    private var infoTable: some View {
        VStack(spacing: 0) {
            infoRow(label: String(localized: "settings.about.developer")) {
                Text("settings.about.developer_name")
            }
            Divider()
            infoRow(label: String(localized: "settings.about.email")) {
                Link("settings.about.email_address",
                     destination: URL(string: "mailto:purecein@gmail.com")!)
                    .foregroundStyle(Color.accentColor)
            }
            Divider()
            infoRow(label: String(localized: "settings.about.github")) {
                Link("settings.about.github_address",
                     destination: URL(string: "https://github.com/purecein/impromptu-app")!)
                    .foregroundStyle(Color.accentColor)
            }
            Divider()
            infoRow(label: String(localized: "settings.about.bundle_id")) {
                Text(Bundle.main.bundleIdentifier ?? "net.ceinfactory.app.impromptu")
                    .foregroundStyle(.secondary)
                    .font(.system(.body, design: .monospaced))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func infoRow<V: View>(label: String, @ViewBuilder value: () -> V) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .leading)
            Spacer()
            value()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    /// Bundle에서 런타임에 읽어오는 버전 문자열
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    // MARK: - Helpers

    private func enabledBinding(for source: String) -> Binding<Bool> {
        Binding(
            get: { settings.isSourceEnabled(source) },
            set: { settings.setSourceEnabled($0, for: source) }
        )
    }

    private func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories    = true
        panel.canChooseFiles          = false
        panel.allowsMultipleSelection = false
        panel.directoryURL            = settings.saveDirectory
        panel.prompt                  = String(localized: "settings.save.directory.select")
        if panel.runModal() == .OK, let url = panel.url {
            settings.saveDirectory = url
            settings.persist()
        }
    }
}

private struct LearnWindowObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> AttachmentView { AttachmentView() }

    func updateNSView(_ view: AttachmentView, context: Context) {
        view.onClose = onClose
    }

    final class AttachmentView: NSView {
        var onClose: (() -> Void)?
        private var closeSubscription: AnyCancellable?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            closeSubscription = nil
            guard window != nil else { return }
            closeSubscription = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
                .sink { [weak self] notification in
                    guard let self, let window = self.window, notification.object as? NSWindow === window else { return }
                    self.onClose?()
                }
        }
    }
}

// MARK: - TriggerRow

private struct TriggerRow: View {
    let label:      String
    let trigger:    SettingsStore.TriggerEvent?
    let isLearning: Bool
    let learnDisabled: Bool
    let onLearn:    () -> Void
    let onCancel:   () -> Void
    let onClear:    () -> Void
    var unassignedLabel: LocalizedStringKey = "trigger.none"

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .frame(minWidth: 28, alignment: .leading)

            if let t = trigger {
                Text(t.displayName)
                    .font(.system(.subheadline, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                Button("trigger.clear", role: .destructive) { onClear() }
                    .controlSize(.mini)
                    .accessibilityLabel(String(format: String(localized: "trigger.accessibility.clear"), label))
            } else {
                Text(unassignedLabel)
                    .foregroundStyle(.tertiary)
                    .font(.subheadline)
            }

            Spacer()

            HStack {
                Button(isLearning ? "trigger.cancel" : "trigger.learn") {
                    isLearning ? onCancel() : onLearn()
                }
                .disabled(learnDisabled)
                .controlSize(.small)
                .tint(isLearning ? .orange : .accentColor)
                .accessibilityLabel(isLearning
                    ? String(format: String(localized: "trigger.accessibility.learn_cancel"), label)
                    : String(format: String(localized: "trigger.accessibility.learn_start"), label))
            }
            .help(Text(learnDisabled ? "settings.midi.learn.unavailable_during_recording" : ""))
        }
    }
}
