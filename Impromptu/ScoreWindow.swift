import SwiftUI
import WebKit
import AppKit
import UniformTypeIdentifiers

// MARK: - ScoreWebViewHolder

/// The view uses the same WKWebView for the score and PDF export.
@MainActor
@Observable
final class ScoreWebViewHolder {
    weak var webView: WKWebView?
    weak var window: NSWindow?
    var finalFrameID: UUID?
}

@MainActor
protocol ScoreWindowControlling: AnyObject {
    func display(_ content: ScoreWindowContent.Source)
    func bringForward()
    func close()
}

@MainActor
final class ScoreWindowManager: LiveScoreWindowPresenting {
    typealias WindowFactory = @MainActor (ScoreWindowContent.Source, Bool, @escaping () -> Void) -> any ScoreWindowControlling

    static let shared = ScoreWindowManager()
    private let makeWindow: WindowFactory
    private var openWindows: [UUID: any ScoreWindowControlling] = [:]
    private var liveWindow: (any ScoreWindowControlling)?
    private var liveItemID: UUID?

    init(makeWindow: @escaping WindowFactory = { ScoreWindowController(content: $0, isLiveWindow: $1, onClose: $2) }) {
        self.makeWindow = makeWindow
    }

    var isLiveScoreOpen: Bool { liveWindow != nil }

    func showLiveScore(_ frame: LiveScoreWindowFrame) {
        liveItemID = nil
        NSApp?.activate()
        if let liveWindow {
            liveWindow.display(.live(frame))
            liveWindow.bringForward()
        } else {
            let controller = makeWindow(.live(frame), true) { [weak self] in
                self?.liveWindow = nil
                self?.liveItemID = nil
            }
            liveWindow = controller
            controller.bringForward()
        }
    }

    func updateLiveScore(_ frame: LiveScoreWindowFrame) {
        if case .finished(_, _, let item) = frame { liveItemID = item?.id }
        liveWindow?.display(.live(frame))
    }

    func hideLiveScore() {
        liveWindow?.close()
    }

    func refresh(item: RecordingItem) {
        openWindows[item.id]?.display(.file(item))
        if liveItemID == item.id, let frame = LiveScoreWindowController.savedFrame(item) {
            liveWindow?.display(.live(frame))
        }
    }

    func open(item: RecordingItem) {
        if let existing = openWindows[item.id] {
            existing.display(.file(item))
            existing.bringForward()
        } else {
            let id = item.id
            let controller = makeWindow(.file(item), false) { [weak self] in
                self?.openWindows.removeValue(forKey: id)
            }
            openWindows[id] = controller
            controller.bringForward()
        }
    }
}

@MainActor
private final class ScoreWindowController: NSWindowController, NSWindowDelegate, ScoreWindowControlling {
    private let holder = ScoreWebViewHolder()
    private let hosting: NSHostingController<ScoreWindowContent>
    private let onClose: () -> Void

    init(content: ScoreWindowContent.Source, isLiveWindow: Bool, onClose: @escaping () -> Void) {
        self.onClose = onClose
        hosting = NSHostingController(rootView: ScoreWindowContent(source: content, holder: holder))
        let title = isLiveWindow ? String(localized: "score.window.live_title") : String(localized: "score.window.title")
        let window = Self.makeWindow(content: hosting, title: title,
                                     frameName: isLiveWindow ? "LiveScoreWindow" : "ScoreWindow")

        holder.window = window
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func display(_ content: ScoreWindowContent.Source) {
        let finalFrameID: UUID?
        if case .live(.finished) = content { finalFrameID = UUID() } else { finalFrameID = nil }
        holder.finalFrameID = finalFrameID
        hosting.rootView = ScoreWindowContent(source: content, holder: holder)
    }

    func bringForward() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { onClose() }

    private static func makeWindow(content: NSViewController, title: String, frameName: String) -> NSWindow {
        let window = NSWindow(contentViewController: content)
        window.title = title
        window.setContentSize(NSSize(width: 820, height: 262))
        window.minSize = NSSize(width: 600, height: 262)
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.setFrameAutosaveName(frameName)
        window.center()
        return window
    }
}

// MARK: - ScoreWindowContent

/// 악보 창 내부 SwiftUI 뷰.
/// 상단: 파일명 + BPM + 악기명 / 중앙: ScoreView / 하단: 내보내기와 닫기
struct ScoreWindowContent: View {
    enum Source {
        case live(LiveScoreWindowFrame)
        case file(RecordingItem)
    }

    var source: Source
    let holder: ScoreWebViewHolder

    private var item: RecordingItem? {
        switch source {
        case .file(let item), .live(.finished(_, _, let item?)): item
        default: nil
        }
    }

    private var bpm: Int? {
        switch source {
        case .live(.playing(_, let bpm)), .live(.finished(_, let bpm, _)): bpm
        case .file(let item): item.savedBPM
        }
    }

    var body: some View {
        let fileURL: URL?
        if case .file(let item) = source { fileURL = item.savedURLs.first } else { fileURL = nil }
        let file = fileURL.flatMap { try? MIDIFileReader.parse(url: $0) }
        return VStack(spacing: 0) {
            headerRow
            Divider()
            scoreArea(file: file, hasFileURL: fileURL != nil)
            Divider()
            footerRow(file: file, fileURL: fileURL)
        }
        .frame(minWidth: 600, minHeight: 262)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Sub-views

    private var headerRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item?.displayName ?? String(localized: "score.window.live_title"))
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let bpm {
                        Text("\(bpm) BPM")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let name = item?.fileInfo.instrumentName, !name.isEmpty {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func scoreArea(file: MIDIParseResult?, hasFileURL: Bool) -> some View {
        Group {
            switch source {
            case .live(.playing(let json, _)), .live(.finished(let json, _, _)):
                LiveScoreWindowWebView(json: json, finalFrameID: holder.finalFrameID, onWebViewCreated: webViewCreated)
            case .file:
                if hasFileURL {
                    ScoreView(events: file?.tickEvents ?? [], bpm: file?.bpm ?? 120,
                              timeSignature: file?.timeSignature ?? MIDIFileWriter.commonTime,
                              onWebViewCreated: webViewCreated)
                } else {
                    Text("score.empty").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func webViewCreated(_ webView: WKWebView) {
        DispatchQueue.main.async { [weak webView, weak holder] in holder?.webView = webView }
    }

    private func footerRow(file: MIDIParseResult?, fileURL: URL?) -> some View {
        HStack(spacing: 10) {
            ScorePDFExportButton(item: item?.isSaved == true ? item : nil, holder: holder,
                                 savedFrameID: holder.finalFrameID)
                .id(holder.finalFrameID)
            if case .file = source {
                ScoreMusicXMLExportButton(file: file, fileURL: fileURL, holder: holder)
            }

            Spacer()

            Button("score.button.close") { holder.window?.close() }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

private struct ScoreMusicXMLExportButton: View {
    let file: MIDIParseResult?
    let fileURL: URL?
    let holder: ScoreWebViewHolder

    @State private var exportError: String?

    var body: some View {
        Button {
            exportMusicXML()
        } label: {
            Label("score.export.musicxml", systemImage: "arrow.down.document")
        }
        .buttonStyle(.bordered)
        .disabled(file == nil || fileURL == nil)
        .alert(Text("score.export.musicxml"), isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("score.button.close", role: .cancel) {}
        } message: {
            Text(verbatim: exportError ?? "")
        }
    }

    private func exportMusicXML() {
        guard let file, let fileURL, let window = holder.window,
              let type = UTType(filenameExtension: "musicxml") else { return }
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(stem).musicxml"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let score = ScoreRenderer.quantizedScore(events: file.tickEvents, bpm: file.bpm,
                                                     timeSignature: file.timeSignature)
            let xml = MusicXMLWriter.xml(for: score, title: stem)
            do {
                try Data(xml.utf8).write(to: url, options: .atomic)
            } catch {
                exportError = String(format: String(localized: "score.export.error.save"), error.localizedDescription)
            }
        }
    }
}

private struct ScorePDFExportButton: View {
    let item: RecordingItem?
    let holder: ScoreWebViewHolder
    let savedFrameID: UUID?

    @State private var isExporting = false
    @State private var exportError: String?

    var body: some View {
        Button {
            exportPDF()
        } label: {
            if isExporting {
                Label("score.export.converting", systemImage: "arrow.down.document")
            } else {
                Label("score.export.button", systemImage: "arrow.down.document")
            }
        }
        .buttonStyle(.bordered)
        .disabled(isExporting || holder.webView == nil || item == nil)

        if let err = exportError {
            Text(verbatim: err)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    private func exportPDF() {
        guard let webView = holder.webView, let item else { return }
        isExporting = true
        exportError = nil

        // Live frames must match the saved take before using the SVG.
        let requireSavedFrame = savedFrameID.map {
            """
            if (document.body.dataset.finalFrame !== '\($0.uuidString)' ||
                document.querySelector('#err').textContent || !document.querySelector('#score svg')) {
                return null;
            }
            """
        } ?? ""

        webView.evaluateJavaScript("""
            (function(){
                \(requireSavedFrame)
                var svg = document.querySelector('#score svg');
                if (svg) {
                    var w = svg.width.baseVal.value;
                    var h = svg.height.baseVal.value;
                    return w + ',' + h;
                }
                return '800,140';
            })()
        """) { [self] result, _ in
            if savedFrameID != nil, (holder.finalFrameID != savedFrameID || !(result is String)) {
                isExporting = false
                exportError = String(localized: "score.export.error.not_ready")
                return
            }
            let size: CGSize
            if let str = result as? String {
                let parts = str.split(separator: ",").compactMap { Double($0) }
                size = CGSize(
                    width:  CGFloat(parts.first ?? 800) + 24,
                    height: CGFloat(parts.dropFirst().first ?? 140) + 24
                )
            } else {
                size = CGSize(width: 824, height: 164)
            }

            let config = WKPDFConfiguration()
            config.rect = CGRect(origin: .zero, size: size)

            webView.createPDF(configuration: config) { [self] pdfResult in
                DispatchQueue.main.async {
                    self.isExporting = false
                    switch pdfResult {
                    case .success(let data):
                        guard self.holder.window?.isVisible == true,
                              self.holder.finalFrameID == self.savedFrameID else { return }
                        self.runSavePanel(data: data, item: item)
                    case .failure(let err):
                        self.exportError = String(format: String(localized: "score.export.error.convert"), err.localizedDescription)
                    }
                }
            }
        }
    }

    private func runSavePanel(data: Data, item: RecordingItem) {
        let panel            = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true

        // 기본 파일명: 원본 .mid 파일명 → .pdf 확장자 변경
        let stem = item.savedURLs.first?.deletingPathExtension().lastPathComponent
            ?? item.displayName
        panel.nameFieldStringValue = "\(stem).pdf"

        let parentWindow = holder.window ?? NSApp.keyWindow
        let doSave = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url)
            } catch {
                DispatchQueue.main.async {
                    self.exportError = String(format: String(localized: "score.export.error.save"), error.localizedDescription)
                }
            }
        }

        if let pw = parentWindow {
            panel.beginSheetModal(for: pw, completionHandler: doSave)
        } else {
            panel.begin(completionHandler: doSave)
        }
    }
}
