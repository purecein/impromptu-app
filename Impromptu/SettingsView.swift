import SwiftUI
import AppKit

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
    @EnvironmentObject var midiManager: MIDIManager
    @EnvironmentObject var audioEngine: AudioEngine
    @EnvironmentObject var settings:    SettingsStore
    @EnvironmentObject var downloader:  SoundFontDownloadManager

    @Environment(SettingsNavigation.self) private var navigation

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailView
        }
        .frame(minWidth: 650, minHeight: 450)
        // 다운로드 실패 알림
        .alert("settings.soundfont.error.title", isPresented: Binding(
            get: { downloader.errorMessage != nil },
            set: { if !$0 { downloader.errorMessage = nil } }
        )) {
            Button("settings.soundfont.error.confirm", role: .cancel) { downloader.errorMessage = nil }
        } message: {
            Text(downloader.errorMessage ?? "")
        }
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
        case .soundFont: soundFontSection
        case .about:     aboutSection
        }
    }

    // MARK: - MIDI 섹션

    private var midiSection: some View {
        Form {
            Section("settings.midi.section.devices") {
                if midiManager.connectedSources.isEmpty {
                    Text("settings.midi.no_device")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(midiManager.connectedSources, id: \.self) { source in
                        deviceRow(for: source)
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
    }

    @ViewBuilder
    private func deviceRow(for displayName: String) -> some View {
        let key        = MIDIManager.normalizedName(displayName)
        let isEnabled  = !settings.disabledSources.contains(key)
        let triggers   = settings.deviceTriggers[key]

        VStack(alignment: .leading, spacing: 8) {
            Toggle(displayName, isOn: enabledBinding(for: key))
                .fontWeight(.medium)

            if isEnabled {
                TriggerRow(
                    label:      String(localized: "settings.midi.trigger.start"),
                    trigger:    triggers?.start,
                    isLearning: settings.isLearning(source: key, role: .start),
                    onLearn:    { settings.startLearning(source: key, role: .start) },
                    onCancel:   { settings.cancelLearning() },
                    onClear:    { settings.clearTrigger(source: key, role: .start) }
                )
                .padding(.leading, 20)

                TriggerRow(
                    label:      String(localized: "settings.midi.trigger.stop"),
                    trigger:    triggers?.stop,
                    isLearning: settings.isLearning(source: key, role: .stop),
                    onLearn:    { settings.startLearning(source: key, role: .stop) },
                    onCancel:   { settings.cancelLearning() },
                    onClear:    { settings.clearTrigger(source: key, role: .stop) }
                )
                .padding(.leading, 20)

                TriggerRow(
                    label:      String(localized: "settings.midi.trigger.bpm_knob"),
                    trigger:    triggers?.bpmKnobCC.map { .init(kind: .cc, number: $0) },
                    isLearning: settings.isLearning(source: key, role: .bpmKnob),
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

    // MARK: - 사운드폰트 섹션

    private var soundFontSection: some View {
        Form {
            Section {
                ForEach(SoundFontCatalogEntry.catalog) { entry in
                    SoundFontEntryRow(entry: entry, downloader: downloader)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("settings.sidebar.soundfont")
        .onAppear { audioEngine.onSoundFontSettingsAppeared?() }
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

            Text("Impromptu")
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
                Text("Hojun, Lee")
            }
            Divider()
            infoRow(label: String(localized: "settings.about.email")) {
                Link("purecein@gmail.com",
                     destination: URL(string: "mailto:purecein@gmail.com")!)
                    .foregroundStyle(Color.accentColor)
            }
            Divider()
            infoRow(label: String(localized: "settings.about.github")) {
                Link("github.com/purecein/impromptu-app",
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
            get: { !settings.disabledSources.contains(source) },
            set: { isEnabled in
                if isEnabled { settings.disabledSources.remove(source) }
                else         { settings.disabledSources.insert(source) }
                settings.persist()
            }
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

// MARK: - SoundFontEntryRow

private struct SoundFontEntryRow: View {
    let entry: SoundFontCatalogEntry
    @ObservedObject var downloader: SoundFontDownloadManager

    private var isInstalled:   Bool { downloader.installedIDs.contains(entry.id) }
    private var isActive:      Bool { downloader.downloadingID == entry.id }
    private var isExtracting:  Bool { isActive && downloader.isExtracting }
    private var isDownloading: Bool { isActive && !downloader.isExtracting }
    private var isOtherBusy:   Bool { downloader.downloadingID != nil && !isActive }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayName)
                    .fontWeight(.medium)
                Text(verbatim: String(format: String(localized: "settings.soundfont.size"), entry.expectedSizeMB))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isInstalled {
                HStack(spacing: 8) {
                    Text("settings.soundfont.installed")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Button(role: .destructive) {
                        downloader.delete(entry)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(String(format: String(localized: "settings.soundfont.accessibility.delete"), entry.displayName))
                }
            } else if isExtracting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("settings.soundfont.extracting")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if isDownloading {
                HStack(spacing: 6) {
                    ProgressView(value: downloader.progress)
                        .progressViewStyle(.linear)
                        .frame(width: 100)
                    Text("\(Int(downloader.progress * 100))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 32, alignment: .trailing)
                    Button("settings.soundfont.cancel") { downloader.cancelDownload() }
                        .controlSize(.mini)
                }
            } else {
                Button("settings.soundfont.download") { downloader.startDownload(for: entry) }
                    .controlSize(.small)
                    .disabled(isOtherBusy)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - TriggerRow

private struct TriggerRow: View {
    let label:      String
    let trigger:    SettingsStore.TriggerEvent?
    let isLearning: Bool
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

            Button(isLearning ? "trigger.cancel" : "trigger.learn") {
                isLearning ? onCancel() : onLearn()
            }
            .controlSize(.small)
            .tint(isLearning ? .orange : .accentColor)
            .accessibilityLabel(isLearning
                ? String(format: String(localized: "trigger.accessibility.learn_cancel"), label)
                : String(format: String(localized: "trigger.accessibility.learn_start"), label))
        }
    }
}
