import SwiftUI
import AppKit

struct StudioView: View {
    @EnvironmentObject var midiManager:    MIDIManager
    @EnvironmentObject var recordingStore: RecordingStore
    @EnvironmentObject var midiPlayer:     MIDIPlayer
    @EnvironmentObject var settings:       SettingsStore

    /// 연결된 소스 중 비활성화되지 않은 것이 하나라도 있으면 true
    private var hasActiveSources: Bool {
        midiManager.connectedSources.contains(where: settings.isSourceEnabled)
    }

    // 시트 / 다이얼로그 상태
    @State private var bpmEditItem:         RecordingItem? = nil
    @State private var deleteConfirmItemID: UUID?          = nil
    @State private var templateEditor: TemplateEditor?

    private struct TemplateEditor: Identifiable {
        let template: Template
        var id: UUID { template.id }
    }

    private var presentsRecordingSave: Binding<Bool> {
        Binding(
            get: { templateEditor == nil && recordingStore.showBPMSheet },
            set: { recordingStore.showBPMSheet = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topSection
            let session = recordingStore.session
            if let id = recordingStore.activeRecordingID,
               LiveScoreMiniView.isVisible(mode: session.template.liveScoreMode, state: session.state) {
                LiveScoreMiniView(bpm: session.effectiveTempo, meter: session.template.timeSignature,
                                  drain: { recordingStore.drainLiveScore(id: id, into: &$0) })
                    .id(id)
            }
            Divider()
            recordingsList
            Divider()
            debugSection
        }
        .frame(minWidth: 480, minHeight: 520, alignment: .topLeading)
        .onAppear {
            // LSUIElement 앱은 applicationIconImage가 자동 세팅되지 않을 수 있음.
            // 삭제 confirmationDialog(NSAlert 기반)에 AppIcon이 표시되려면 여기서 보장.
            if let url  = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
               let icon = NSImage(contentsOf: url) {
                NSApp.applicationIconImage = icon
            }
        }

        .sheet(item: $templateEditor) { editor in
            TemplateEditorView(template: editor.template)
        }
        // ── BPM 저장 시트 ────────────────────────────────────────────────────
        .sheet(isPresented: presentsRecordingSave,
               onDismiss: recordingStore.cancelSave) {
            BPMSaveSheet(
                title: String(localized: "studio.sheet.bpm_save"),
                initialBPM: recordingStore.defaultBPM,
                initialTimeSignature: recordingStore.defaultTimeSignature,
                onSave: { bpm, signature in recordingStore.savePending(bpm: bpm, timeSignature: signature) },
                onCancel: recordingStore.cancelSave
            )
        }

        // ── BPM 편집 시트 ────────────────────────────────────────────────────
        .sheet(item: $bpmEditItem) { item in
            let parsed = item.savedURLs.first.flatMap { try? MIDIFileReader.parse(url: $0) }
            BPMSaveSheet(
                title: String(localized: "studio.sheet.bpm_edit"),
                filename: item.savedURLs.first?.deletingPathExtension().lastPathComponent ?? item.displayName,
                initialBPM: parsed?.bpm ?? item.savedBPM ?? recordingStore.defaultBPM,
                initialTimeSignature: parsed?.timeSignature ?? item.timeSignature,
                onSave: { bpm, signature in
                    recordingStore.editBPM(itemID: item.id, newBPM: bpm, timeSignature: signature)
                    if let updated = recordingStore.items.first(where: { $0.id == item.id }) {
                        ScoreWindowManager.shared.refresh(item: updated)
                    }
                    bpmEditItem = nil
                },
                onCancel: { bpmEditItem = nil }
            )
        }

        // ── 삭제 확인 다이얼로그 ─────────────────────────────────────────────
        // confirmationDialog 는 Ventura 디버그 빌드에서 LaunchServices 캐시 문제로
        // 회색 기본 아이콘이 나온다. NSAlert를 직접 생성해 alert.icon을 명시 지정.
        .onChange(of: deleteConfirmItemID) { _, itemID in
            guard let itemID else { return }
            deleteConfirmItemID = nil   // 상태 즉시 초기화
            showDeleteAlert(itemID: itemID)
        }
    }

    // MARK: - Delete alert (NSAlert 직접 생성 — AppIcon 명시 지정)

    private func showDeleteAlert(itemID: UUID) {
        let alert = NSAlert()
        alert.messageText     = String(localized: "studio.alert.delete.title")
        alert.informativeText = String(localized: "studio.alert.delete.message")
        alert.alertStyle      = .warning

        // AppIcon.icns 직접 로드 — LaunchServices 캐시 미사용
        if let url  = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            alert.icon = icon
        }

        let deleteBtn = alert.addButton(withTitle: String(localized: "studio.alert.delete.confirm"))
        deleteBtn.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "studio.alert.delete.cancel"))

        let perform: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            if self.midiPlayer.isPlaying(itemID) { self.midiPlayer.stop() }
            self.recordingStore.deleteItem(itemID)
        }

        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: perform)
        } else {
            perform(alert.runModal())
        }
    }

    // MARK: - Top section

    private var topSection: some View {
        let sessionID = recordingStore.activeRecordingID
        let canStop = sessionID != nil
        return VStack(alignment: .leading, spacing: 10) {

            CurrentSessionCard { template in
                templateEditor = TemplateEditor(template: template)
            }

            // 레코딩 버튼 (시각적 토글 — ⌘R 시작, ⌘. 종료)
            Button {
                recordingStore.performRecordingAction(displayedSessionID: sessionID)
            } label: {
                Label(
                    canStop ? "studio.button.record_stop" : "studio.button.record_start",
                    systemImage: canStop
                        ? "stop.circle.fill" : "record.circle"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(canStop ? .gray : .red)
            .keyboardShortcut("r", modifiers: .command)   // ⌘R — 시작 (토글 공용)
            .disabled(!hasActiveSources && !canStop)
            .help(
                !hasActiveSources && !canStop
                    ? (midiManager.connectedSources.isEmpty
                       ? "studio.help.no_device"
                       : "studio.help.all_disabled")
                    : ""
            )

            // ⌘. — 레코딩 종료 전용 단축키 (숨김 버튼)
            Button("") { recordingStore.stopRecording() }
                .keyboardShortcut(".", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .padding()
    }

    // MARK: - Recordings list

    private var recordingsList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("studio.list.title")
                    .font(.headline)
                Spacer()
                Text(verbatim: String(format: String(localized: "studio.list.count"), recordingStore.items.count))
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)

            if recordingStore.items.isEmpty {
                Text("studio.list.empty")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(recordingStore.items) { item in
                            RecordingRow(
                                item:        item,
                                store:       recordingStore,
                                onBPMEdit:   { bpmEditItem = item },
                                onShowScore: { ScoreWindowManager.shared.open(item: item) },
                                onDelete:    { deleteConfirmItemID = item.id }
                            )
                            Divider().padding(.leading)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
        }
    }

    // MARK: - Debug section

    private var debugSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("studio.debug.midi_input")
                .font(.headline)
            Text(midiManager.lastEventDescription)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: - Recording row

private struct RecordingRow: View {
    let item:        RecordingItem
    let store:       RecordingStore
    let onBPMEdit:   () -> Void
    let onShowScore: () -> Void
    let onDelete:    () -> Void

    @EnvironmentObject var midiPlayer: MIDIPlayer

    private var isPlaying: Bool { midiPlayer.isPlaying(item.id) }

    // DateComponentsFormatter: 시스템 로케일 기반 재생 시간 표시
    // 예) 영어: "2 min, 14 sec" / 한국어: "2분 14초"
    private static let durationFormatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle      = .abbreviated
        f.allowedUnits    = [.minute, .second]
        f.zeroFormattingBehavior = .dropLeading
        return f
    }()

    // RelativeDateTimeFormatter: 시스템 로케일 기반 상대 시간 표시
    // 예) 영어: "just now", "today", "yesterday", "2 days ago"
    //     한국어: "방금 전", "오늘", "어제", "2일 전"
    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle    = .full
        f.dateTimeStyle = .named
        return f
    }()

    private var durationText: String {
        guard let d = item.duration, d > 0 else { return "" }
        return Self.durationFormatter.string(from: d) ?? ""
    }

    private var relativeTimeText: String {
        Self.relativeFormatter.localizedString(for: item.date, relativeTo: Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {

            // 상단 행: 파일명 + 상대시간 + 미저장 뱃지
            HStack {
                Text(item.displayName)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text(relativeTimeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !item.isSaved {
                    Text("studio.row.unsaved")
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2))
                        .foregroundStyle(.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }

            // 하단 행: BPM + 재생시간 + 버튼들
            HStack(spacing: 6) {
                if let bpm = item.savedBPM {
                    Text("templates.list.bpm \(bpm)")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                if !durationText.isEmpty {
                    Text(durationText)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }

                Spacer()

                // 미저장: 저장 버튼
                if !item.isSaved {
                    Button("studio.row.button.save") { store.retrySave(itemID: item.id) }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                // 저장된 항목 전용 버튼
                if item.isSaved {
                    // ▶ / ■
                    Button {
                        if isPlaying {
                            midiPlayer.stop()
                        } else if let url = item.savedURLs.first {
                            midiPlayer.play(url: url, itemID: item.id)
                        }
                    } label: {
                        Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isPlaying ? .orange : .primary)
                    .accessibilityLabel(isPlaying ? "studio.row.accessibility.stop" : "studio.row.accessibility.play")

                    // 악보 창
                    Button { onShowScore() } label: {
                        Image(systemName: "music.note.list")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("studio.row.accessibility.score")

                    // BPM · 박자 편집
                    Button { onBPMEdit() } label: {
                        Label("studio.row.button.bpm_meter", systemImage: "metronome")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("studio.row.accessibility.bpm")
                    .help("studio.row.accessibility.bpm")

                    // Finder에서 열기
                    Button {
                        if let url = item.savedURLs.first {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("studio.row.accessibility.finder")
                }

                // 삭제
                Button(role: .destructive) { onDelete() } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("studio.row.accessibility.delete")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}
