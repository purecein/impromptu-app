import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - ScoreWebViewHolder

/// Window reference and generation marker for the displayed final score.
@MainActor
@Observable
final class ScoreWebViewHolder {
    weak var window: NSWindow?
    var finalFrameID: UUID?
    let pdfExport = ScorePDFExportController()
}

@MainActor
protocol ScorePDFExporting: AnyObject {
    func pdf(json: String, title: String) async throws -> Data
    func cancel()
}

@MainActor
@Observable
final class ScorePDFExportController {
    private let makeExporter: () -> any ScorePDFExporting
    @ObservationIgnored private var exporter: (any ScorePDFExporting)?
    private(set) var task: Task<Void, Never>?
    private(set) var isClosed = false

    convenience init() {
        self.init(makeExporter: { ScorePDFExporter() })
    }

    init(makeExporter: @escaping () -> any ScorePDFExporting) {
        self.makeExporter = makeExporter
    }

    var isExporting: Bool { task != nil }

    func start(json: String, title: String, isCurrent: @escaping () -> Bool = { true },
               completion: @escaping (Result<Data, any Error>) -> Void) {
        guard !isClosed, !isExporting, isCurrent() else { return }
        let exporter = makeExporter()
        self.exporter = exporter
        task = Task { [weak self] in
            let result: Result<Data, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await exporter.pdf(json: json, title: title))
            } catch {
                result = .failure(error)
            }
            guard let self, !self.isClosed, !Task.isCancelled else { return }
            self.exporter = nil
            self.task = nil
            guard isCurrent() else { return }
            completion(result)
        }
    }

    func close() {
        isClosed = true
        task?.cancel()
        exporter?.cancel()
        exporter = nil
        task = nil
    }
}

@MainActor
@Observable
final class FileScoreState {
    struct Presentation {
        let treble: ScoreRenderer.QuantizedScore
        let bass: ScoreRenderer.QuantizedScore?
        let json: String

        init(treble: ScoreRenderer.QuantizedScore, bass: ScoreRenderer.QuantizedScore? = nil) {
            self.treble = treble
            self.bass = bass
            json = ScoreRenderer.buildJSON(for: treble, bass: bass)
        }

        func musicXML(title: String) -> String {
            MusicXMLWriter.xml(for: treble, bass: bass, title: title)
        }
    }

    static let gridKey = "score.cleanup.grid"
    private let defaults: UserDefaults
    private var file: MIDIParseResult?
    private var original: Presentation?
    private(set) var generation: UInt64 = 0
    private(set) var presentation: Presentation? {
        didSet { generation += 1 }
    }
    private(set) var appliedGrid: ScoreCleanup.Grid?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var preferredGrid: ScoreCleanup.Grid {
        defaults.string(forKey: Self.gridKey).flatMap(ScoreCleanup.Grid.init(rawValue:)) ?? .eighth
    }

    var canClean: Bool { file.map { ScoreRenderer.supportsCleanup(ppqn: $0.ppqn) } ?? false }

    func load(_ file: MIDIParseResult?) {
        self.file = file
        original = file.map {
            Presentation(treble: ScoreRenderer.quantizedScore(
                events: $0.tickEvents, bpm: $0.bpm, timeSignature: $0.timeSignature
            ))
        }
        if let appliedGrid, apply(appliedGrid) { return }
        restore()
    }

    func clean() {
        _ = apply(preferredGrid)
    }

    func select(_ grid: ScoreCleanup.Grid) {
        if apply(grid) { defaults.set(grid.rawValue, forKey: Self.gridKey) }
    }

    func restore() {
        presentation = original
        appliedGrid = nil
    }

    private func apply(_ grid: ScoreCleanup.Grid) -> Bool {
        guard let file, let staves = ScoreRenderer.cleanedStaves(from: file, grid: grid),
              let treble = staves[.right], let bass = staves[.left] else { return false }
        presentation = Presentation(treble: treble, bass: bass)
        appliedGrid = grid
        return true
    }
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
    private let fileScore = FileScoreState()
    private let hosting: NSHostingController<ScoreWindowContent>
    private let onClose: () -> Void

    init(content: ScoreWindowContent.Source, isLiveWindow: Bool, onClose: @escaping () -> Void) {
        self.onClose = onClose
        fileScore.load(content.parsedFile)
        hosting = NSHostingController(rootView: ScoreWindowContent(source: content, holder: holder, fileScore: fileScore))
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
        fileScore.load(content.parsedFile)
        hosting.rootView = ScoreWindowContent(source: content, holder: holder, fileScore: fileScore)
    }

    func bringForward() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        holder.pdfExport.close()
        onClose()
    }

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

        var fileURL: URL? {
            guard case .file(let item) = self else { return nil }
            return item.savedURLs.first
        }

        var parsedFile: MIDIParseResult? { fileURL.flatMap { try? MIDIFileReader.parse(url: $0) } }
    }

    var source: Source
    let holder: ScoreWebViewHolder
    let fileScore: FileScoreState
    @AppStorage(FileScoreState.gridKey) private var preferredGrid = ScoreCleanup.Grid.eighth

    private let cleanedMinHeight: CGFloat = 350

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
        let presentation = fileScore.presentation
        VStack(spacing: 0) {
            headerRow
            Divider()
            scoreArea(presentation: presentation)
            Divider()
            footerRow(presentation: presentation)
        }
        .frame(minWidth: 600, minHeight: fileScore.appliedGrid == nil ? 262 : cleanedMinHeight)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: fileScore.appliedGrid != nil) { _, isCleaned in
            guard isCleaned, let window = holder.window else { return }
            let size = window.contentRect(forFrameRect: window.frame).size
            if size.height < cleanedMinHeight {
                window.setContentSize(NSSize(width: size.width, height: cleanedMinHeight))
            }
        }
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
                        Text("templates.list.bpm \(bpm)")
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
            if case .file = source { cleanupControls }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var cleanupControls: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(ScoreCleanup.Grid.allCases, id: \.self) { grid in
                    Button {
                        fileScore.select(grid)
                    } label: {
                        if grid == (fileScore.appliedGrid ?? preferredGrid) {
                            Label(grid.title, systemImage: "checkmark")
                        } else {
                            Text(grid.title)
                        }
                    }
                }
            } label: {
                Text("score.cleanup.button")
            } primaryAction: {
                fileScore.clean()
            }
            .disabled(!fileScore.canClean)

            if fileScore.appliedGrid != nil {
                Button("score.cleanup.restore") { fileScore.restore() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func scoreArea(presentation: FileScoreState.Presentation?) -> some View {
        Group {
            switch source {
            case .live(.playing(let json, _)), .live(.finished(let json, _, _)):
                LiveScoreWindowWebView(json: json, finalFrameID: holder.finalFrameID)
            case .file:
                if let presentation {
                    ScoreView(fileJSON: presentation.json)
                } else if source.fileURL != nil {
                    ScoreView(events: [], bpm: 120)
                } else {
                    Text("score.empty").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var finishedScoreJSON: String? {
        if case .live(.finished(let json, _, _)) = source { return json }
        return nil
    }

    private func footerRow(presentation: FileScoreState.Presentation?) -> some View {
        HStack(spacing: 10) {
            ScorePDFExportButton(item: item?.isSaved == true ? item : nil,
                                 json: presentation?.json ?? finishedScoreJSON,
                                 bpm: presentation?.treble.bpm ?? item?.savedBPM ?? 120, holder: holder,
                                 fileScore: fileScore, fileGeneration: fileScore.generation,
                                 savedFrameID: holder.finalFrameID)
                .id(holder.finalFrameID)
            if case .file = source {
                ScoreMusicXMLExportButton(presentation: presentation, fileURL: source.fileURL, holder: holder)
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

private extension ScoreCleanup.Grid {
    var title: LocalizedStringKey {
        switch self {
        case .quarter: "score.cleanup.grid.quarter"
        case .eighth: "score.cleanup.grid.eighth"
        case .sixteenth: "score.cleanup.grid.sixteenth"
        }
    }
}

private struct ScoreMusicXMLExportButton: View {
    let presentation: FileScoreState.Presentation?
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
        .disabled(presentation == nil || fileURL == nil)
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
        guard let presentation, let fileURL, let window = holder.window,
              let type = UTType(filenameExtension: "musicxml") else { return }
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(stem).musicxml"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let xml = presentation.musicXML(title: stem)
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
    let json: String?
    let bpm: Int
    let holder: ScoreWebViewHolder
    let fileScore: FileScoreState
    let fileGeneration: UInt64
    let savedFrameID: UUID?

    @State private var exportError: String?

    private var isExporting: Bool { holder.pdfExport.isExporting }
    private var isCurrent: Bool {
        if let savedFrameID { return holder.finalFrameID == savedFrameID }
        return fileScore.generation == fileGeneration
    }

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
        .disabled(isExporting || item == nil || json == nil)

        if let err = exportError {
            Text(verbatim: err)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    private func exportPDF() {
        guard let item, let json, !isExporting, !holder.pdfExport.isClosed else { return }
        let stem = item.savedURLs.first?.deletingPathExtension().lastPathComponent ?? item.displayName
        let title = String(localized: "score.export.pdf.title \(stem) \(bpm)")
        exportError = nil
        holder.pdfExport.start(json: json, title: title, isCurrent: { isCurrent }) { result in
            switch result {
            case .success(let data):
                guard holder.window?.isVisible == true else { return }
                runSavePanel(data: data, item: item)
            case .failure(let error):
                exportError = String(format: String(localized: "score.export.error.convert"), error.localizedDescription)
            }
        }
    }

    private func runSavePanel(data: Data, item: RecordingItem) {
        let panel            = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true

        // 기본 파일명: 원본 .mid 파일명 → .pdf 확장자 변경
        let stem = item.savedURLs.first?.deletingPathExtension().lastPathComponent
            ?? item.displayName
        panel.nameFieldStringValue = "\(stem).pdf"

        guard let parentWindow = holder.window else { return }
        panel.beginSheetModal(for: parentWindow) { response in
            guard !holder.pdfExport.isClosed, isCurrent,
                  response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                exportError = String(format: String(localized: "score.export.error.save"), error.localizedDescription)
            }
        }
    }
}
