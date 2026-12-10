import AVFoundation
import SwiftUI
import WebKit

enum LiveScoreWindowFrame {
    case playing(json: String, bpm: Int)
    case finished(json: String, bpm: Int, item: RecordingItem?)
}

@MainActor
protocol LiveScoreWindowPresenting: AnyObject {
    var isLiveScoreOpen: Bool { get }
    func showLiveScore(_ frame: LiveScoreWindowFrame)
    func updateLiveScore(_ frame: LiveScoreWindowFrame)
    func hideLiveScore()
}

@MainActor
final class LiveScoreWindowController {
    private let window: any LiveScoreWindowPresenting
    private var sessionID: UUID?
    private var shownSessionID: UUID?
    private var finishedItemID: UUID?
    private var engine = LiveScoreEngine(measureLimit: LiveScoreEngine.fullVisibleMeasures)
    private var bpm = 120
    private var meter = MIDIFileWriter.commonTime
    private var polling: Task<Void, Never>?

    init(window: any LiveScoreWindowPresenting) {
        self.window = window
    }

    deinit { polling?.cancel() }

    static func isVisible(mode: LiveScoreMode, state: RecordingSession.State) -> Bool {
        mode == .full && (state == .waitingForFirstNote || state == .recording)
    }

    func synchronize(id: UUID, session: RecordingSession, drain: @escaping (inout LiveScoreFeed) -> Void) {
        guard Self.isVisible(mode: session.template.liveScoreMode, state: session.state) else {
            if sessionID == id {
                end(id: id)
                shownSessionID = nil
                window.hideLiveScore()
            }
            return
        }

        let previousBPM = bpm
        let previousMeter = meter
        bpm = session.effectiveTempo
        meter = session.template.timeSignature
        if shownSessionID != id {
            polling?.cancel()
            sessionID = id
            shownSessionID = id
            finishedItemID = nil
            engine = LiveScoreEngine(measureLimit: LiveScoreEngine.fullVisibleMeasures)
            window.showLiveScore(liveFrame())
        } else if window.isLiveScoreOpen, bpm != previousBPM || meter != previousMeter {
            window.updateLiveScore(liveFrame())
        }

        guard window.isLiveScoreOpen, session.state == .recording, polling == nil else { return }
        polling = Task { [weak self] in
            var spare = LiveScoreFeed()
            while !Task.isCancelled {
                do { try await Task.sleep(for: LiveScoreRenderThrottle.interval) } catch { return }
                guard !Task.isCancelled, let self, self.sessionID == id else { return }
                guard self.window.isLiveScoreOpen else {
                    self.end(id: id)
                    return
                }
                drain(&spare)
                guard spare.count > 0 else { continue }
                let dropped = spare.dropped
                self.engine.ingest(spare.consume(), dropped: dropped, bpm: self.bpm, meter: self.meter)
                self.window.updateLiveScore(self.liveFrame())
            }
        }
    }

    private func liveFrame() -> LiveScoreWindowFrame {
        .playing(json: engine.liveJSON(bpm: bpm, meter: meter), bpm: bpm)
    }

    func end(id: UUID) {
        guard sessionID == id else { return }
        sessionID = nil
        polling?.cancel()
        polling = nil
        engine = LiveScoreEngine(measureLimit: LiveScoreEngine.fullVisibleMeasures)
    }

    func finish(id: UUID, item: RecordingItem?, sessionBPM: Int, meter: TimeSignature,
                tracks: [String: [TimedMIDIEvent]], origin: UInt64) {
        guard sessionID == id else { return }
        end(id: id)
        guard window.isLiveScoreOpen else { return }
        finishedItemID = item?.id
        if let item, let frame = Self.savedFrame(item) {
            window.updateLiveScore(frame)
            return
        }

        let events = tracks.flatMap { source, events in
            events.compactMap { timed in
                LiveScoreFeed.Event(timed.event, elapsedHostTime: timed.hostTime - min(origin, timed.hostTime),
                                    source: source)
            }
        }
        let json = LiveScoreEngine.finalJSON(events: events, savedBPM: sessionBPM, meter: meter)
        window.updateLiveScore(.finished(json: json, bpm: sessionBPM, item: item?.isSaved == false ? item : nil))
    }

    func saved(item: RecordingItem) {
        guard finishedItemID == item.id, window.isLiveScoreOpen, let frame = Self.savedFrame(item) else { return }
        window.updateLiveScore(frame)
    }

    static func savedFrame(_ item: RecordingItem) -> LiveScoreWindowFrame? {
        guard let bpm = item.savedBPM, !item.savedURLs.isEmpty else { return nil }
        // A multi-port take stores one SMF per source. Pair notes using each file's saved ticks.
        var events: [LiveScoreFeed.Event] = []
        for url in item.savedURLs {
            guard let file = try? MIDIFileReader.parse(url: url), file.ppqn > 0 else { return nil }
            let secondsPerTick = 60 / (Double(max(bpm, 1)) * Double(file.ppqn))
            for tick in file.tickEvents {
                let elapsed = AVAudioTime.hostTime(forSeconds: Double(tick.absoluteTick) * secondsPerTick)
                if let note = LiveScoreFeed.Event(tick.event, elapsedHostTime: elapsed, source: url.path) {
                    events.append(note)
                }
            }
        }
        let json = LiveScoreEngine.finalJSON(events: events, savedBPM: bpm, meter: item.timeSignature)
        return .finished(json: json, bpm: bpm, item: item)
    }
}

/// Shares ScoreView's page and coalescing coordinator while allowing the final frame to scroll manually.
struct LiveScoreWindowWebView: NSViewRepresentable {
    let json: String
    let finalFrameID: UUID?
    let onWebViewCreated: (WKWebView) -> Void

    func makeCoordinator() -> ScoreView.Coordinator { ScoreView.Coordinator(live: true) }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.appearance = NSAppearance(named: .aqua)
        webView.navigationDelegate = context.coordinator
        webView.loadHTMLString(Self.html, baseURL: Bundle.main.resourceURL)
        context.coordinator.request(webJSON, in: webView)
        onWebViewCreated(webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.request(webJSON, in: webView)
    }

    private var webJSON: String {
        guard let finalFrameID else { return json }
        return "{\"finalFrame\":\"\(finalFrameID.uuidString)\",\(json.dropFirst())"
    }

    private static let html = ScoreView.htmlTemplate.replacingOccurrences(
        of: "window.renderScore = renderScore;",
        with: """
        window.renderScore = (json) => {
          const finalFrame = JSON.parse(json).finalFrame;
          if (finalFrame) {
            document.documentElement.classList.remove('live');
            window.removeEventListener('resize', showLatestScore);
          }
          renderScore(json, !finalFrame);
          if (finalFrame) {
            document.body.scrollLeft = 0;
          }
          document.body.dataset.finalFrame = finalFrame || '';
        };
        """
    )
}
