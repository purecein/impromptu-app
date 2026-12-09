import SwiftUI

enum SessionStatus: Equatable {
    case idle, waitingForFirstNote, recording

    init(state: RecordingSession.State) {
        switch state {
        case .idle: self = .idle
        case .waitingForFirstNote: self = .waitingForFirstNote
        case .recording: self = .recording
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .idle: "studio.status.idle"
        case .waitingForFirstNote: "studio.status.waiting_for_first_note"
        case .recording: "studio.status.recording"
        }
    }

    var symbol: String {
        switch self {
        case .idle: "music.note"
        case .waitingForFirstNote: "hourglass"
        case .recording: "record.circle.fill"
        }
    }
}

enum SessionSummary {
    static func tempoLine(for template: Template, effectiveTempo: Int) -> String {
        let bpm = effectiveTempo == template.tempo.bpm
            ? String(localized: "templates.list.bpm \(effectiveTempo)")
            : String(localized: "studio.session.adjusted_bpm \(effectiveTempo)")
        if template.tempo.isFreeTempo {
            return String(localized: "templates.free_tempo") + " · " + bpm
        }
        let metronome = template.metronomeEnabled
            ? String(localized: "studio.session.metronome.on")
            : String(localized: "studio.session.metronome.off")
        return [bpm, meter(for: template), metronome].joined(separator: " · ")
    }

    static func meter(for template: Template) -> String {
        let meter = template.timeSignature
        return template.tempo.isFreeTempo ? "—" : "\(meter.numerator)/\(meter.denominator)"
    }

    static func presetLine(for resolved: ResolvedSoundFontPreset?) -> String {
        guard let resolved else { return "" }
        let requested = "\(resolved.requested.fontId) · \(resolved.requested.name)"
        switch resolved.status {
        case .normal: return "\(resolved.fontName) · \(resolved.preset.name)"
        case .missingFile: return String(localized: "studio.session.preset_missing \(requested)")
        case .loadFailed: return String(localized: "studio.session.preset_load_failed \(requested)")
        }
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(start)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

struct CurrentSessionCard: View {
    @EnvironmentObject private var store: RecordingStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SettingsNavigation.self) private var settingsNavigation
    @State private var showsSelector = false

    let editTemplate: (Template) -> Void

    var body: some View {
        let template = store.currentTemplate
        let status = SessionStatus(state: store.session.state)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("studio.session.title")
                Spacer()
                if status == .waitingForFirstNote && !reduceMotion {
                    PhaseAnimator([1.0, 0.6]) { opacity in
                        Text(status.title).opacity(opacity)
                    } animation: { _ in
                        .easeInOut(duration: 0.75)
                    }
                } else {
                    Text(status.title)
                }
                if status == .recording, let start = store.session.startedAt {
                    TimelineView(.periodic(from: start, by: 1)) { timeline in
                        Text(SessionSummary.elapsed(from: start, to: timeline.date))
                            .monospacedDigit()
                    }
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("studio.session.template")
                        .foregroundStyle(.secondary)
                    Text(template.name)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Button("studio.session.change") { showsSelector.toggle() }
                        .disabled(status == .recording)
                        .popover(isPresented: $showsSelector, arrowEdge: .bottom) {
                            TemplateSelector(
                                select: { id in
                                    if store.selectTemplate(id: id) { showsSelector = false }
                                },
                                edit: {
                                    showsSelector = false
                                    editTemplate(store.currentTemplate)
                                },
                                manage: {
                                    showsSelector = false
                                    settingsNavigation.showTemplates()
                                    openWindow(id: "settings")
                                    NSApp.activate(ignoringOtherApps: true)
                                }
                            )
                            .disabled(status == .recording)
                        }
                }
                Text(SessionSummary.tempoLine(for: template, effectiveTempo: store.session.effectiveTempo))
                    .monospacedDigit()
                Text(SessionSummary.presetLine(for: store.livePreset))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
        .onChange(of: status) { _, status in
            if status == .recording { showsSelector = false }
        }
    }
}

private struct TemplateSelector: View {
    @Environment(TemplateManager.self) private var manager
    @EnvironmentObject private var store: RecordingStore

    let select: (UUID) -> Void
    let edit: () -> Void
    let manage: () -> Void

    var body: some View {
        let templates = manager.orderedTemplates
        VStack(alignment: .leading, spacing: 8) {
            Text("studio.selector.title")
                .font(.headline)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(templates, id: \.id) { template in
                        row(template)
                    }
                }
            }
            .frame(height: CGFloat(min(templates.count, 7)) * 30)

            Divider()

            HStack {
                Button("studio.selector.edit", action: edit)
                Spacer()
                Button("studio.selector.manage", action: manage)
            }
        }
        .padding(12)
        .frame(width: 340)
    }

    private func row(_ template: Template) -> some View {
        let isSelected = template.id == store.currentTemplateID
        return Button { select(template.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
                    .frame(width: 14)
                Text(verbatim: template.isDefault ? "⭐" : "")
                    .frame(width: 18)
                    .accessibilityLabel(Text("templates.default"))
                    .accessibilityHidden(!template.isDefault)
                Text(template.name)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(template.name)
                Group {
                    if template.tempo.isFreeTempo {
                        Text("templates.free_tempo")
                    } else {
                        Text("templates.list.bpm \(template.tempo.bpm)")
                    }
                    Text(SessionSummary.meter(for: template))
                        .frame(minWidth: 34, alignment: .trailing)
                }
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            .padding(.horizontal, 6)
            .frame(height: 30)
            .background(isSelected ? Color.accentColor.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
