import SwiftUI
import WebKit

/// Also guards actual WebKit submissions, which can be delayed by page load or evaluation.
struct LiveScoreRenderThrottle {
    static let interval: Duration = .milliseconds(100)
    private var lastRender: ContinuousClock.Instant?

    func remaining(at now: ContinuousClock.Instant) -> Duration {
        lastRender.map { max(.zero, now.duration(to: $0 + Self.interval)) } ?? .zero
    }

    mutating func shouldRender(at now: ContinuousClock.Instant) -> Bool {
        guard remaining(at: now) == .zero else { return false }
        lastRender = now
        return true
    }
}

struct LiveScoreMiniView: View {
    let bpm: Int
    let meter: TimeSignature
    let drain: (inout LiveScoreFeed) -> Void
    var onWebViewCreated: ((WKWebView) -> Void)? = nil

    @State private var engine = LiveScoreEngine()
    @State private var scoreJSON: String?

    private struct Timing: Equatable {
        let bpm: Int
        let meter: TimeSignature
    }

    static func isVisible(mode: LiveScoreMode, state: RecordingSession.State) -> Bool {
        mode == .mini && (state == .waitingForFirstNote || state == .recording)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("studio.live_score.mini")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            let json = scoreJSON ?? ScoreRenderer.buildLiveJSON(groups: [], bpm: bpm, timeSignature: meter,
                                                                limit: LiveScoreEngine.visibleMeasures)
            ScoreView(liveJSON: json, onWebViewCreated: onWebViewCreated)
                .allowsHitTesting(false)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .frame(height: 160)
        .task(id: Timing(bpm: bpm, meter: meter)) {
            scoreJSON = engine.liveJSON(bpm: bpm, meter: meter)
            var spare = LiveScoreFeed()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: LiveScoreRenderThrottle.interval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                drain(&spare)
                guard spare.count > 0 else { continue }
                let dropped = spare.dropped
                engine.ingest(spare.consume(), dropped: dropped, bpm: bpm, meter: meter)
                scoreJSON = engine.liveJSON(bpm: bpm, meter: meter)
            }
        }
    }
}
