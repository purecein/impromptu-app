import SwiftUI
import WebKit

/// MIDI 파일 악보를 VexFlow SVG로 렌더링하는 macOS 뷰.
///
/// WKWebView를 NSViewRepresentable로 래핑.
/// 번들의 vexflow.js를 baseURL 로드 방식으로 사용하며,
/// ScoreRenderer가 생성한 JSON을 JavaScript 함수 인자로 전달.
/// 악보가 긴 경우 수평 스크롤 가능.
///
/// 사용 예:
///   ScoreView(url: someURL)
///   ScoreView(url: someURL, onWebViewCreated: { wv in holder.webView = wv })
struct ScoreView: NSViewRepresentable {

    let events: [TickedMIDIEvent]
    let bpm:    Int
    let timeSignature: TimeSignature
    private var liveJSON: String? = nil

    /// 생성된 WKWebView 참조를 외부에 전달하는 콜백 (PDF 내보내기 등에 활용)
    var onWebViewCreated: ((WKWebView) -> Void)? = nil

    // MARK: - Convenience inits

    /// 저장된 MIDI 파일 URL에서 직접 생성
    init(url: URL, onWebViewCreated: ((WKWebView) -> Void)? = nil) {
        let parsed  = try? MIDIFileReader.parse(url: url)
        self.events = parsed?.tickEvents ?? []
        self.bpm    = parsed?.bpm ?? 120
        self.timeSignature = parsed?.timeSignature ?? MIDIFileWriter.commonTime
        self.onWebViewCreated = onWebViewCreated
    }

    /// 이미 파싱된 이벤트 배열로 생성
    init(events: [TickedMIDIEvent], bpm: Int, timeSignature: TimeSignature = MIDIFileWriter.commonTime,
         onWebViewCreated: ((WKWebView) -> Void)? = nil) {
        self.events = events
        self.bpm    = bpm
        self.timeSignature = timeSignature
        self.onWebViewCreated = onWebViewCreated
    }

    init(liveJSON: String, onWebViewCreated: ((WKWebView) -> Void)? = nil) {
        self.init(events: [], bpm: 120, onWebViewCreated: onWebViewCreated)
        self.liveJSON = liveJSON
    }

    // MARK: - NSViewRepresentable

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero)
        webView.navigationDelegate = context.coordinator
        // 라이트 모드 강제 (SVG 색상 일관성)
        webView.appearance = NSAppearance(named: .aqua)

        // HTML 로드 — vexflow.js는 번들 리소스에서 읽음
        let baseURL = Bundle.main.resourceURL
        webView.loadHTMLString(Self.htmlTemplate, baseURL: baseURL)

        // JSON은 didFinish 후 렌더링 — Coordinator에 큐잉
        context.coordinator.request(json, in: webView)

        // 참조 전달
        onWebViewCreated?(webView)
        return webView
    }

    private var json: String {
        liveJSON ?? ScoreRenderer.buildJSON(events: events, bpm: bpm, timeSignature: timeSignature)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.request(json, in: webView)
    }

    func makeCoordinator() -> Coordinator { Coordinator(live: liveJSON != nil) }

    static let renderScript = "window.renderScore(json, live);"

    /// Coalesces requests to the latest frame, including a return to the frame already submitted.
    struct RenderQueue {
        private(set) var pending: String?
        private var lastSubmitted: String?

        mutating func request(_ json: String) {
            pending = Self.sameFrame(json, lastSubmitted) ? nil : json
        }

        mutating func take() -> String? {
            guard let pending else { return nil }
            lastSubmitted = pending
            self.pending = nil
            return pending
        }

        private static func sameFrame(_ json: String, _ submitted: String?) -> Bool {
            guard let submitted else { return false }
            if json == submitted { return true }
            // ScoreRenderer's JSONEncoder can reorder keys without changing its byte count.
            guard json.utf8.count == submitted.utf8.count,
                  let lhs = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary,
                  let rhs = try? JSONSerialization.jsonObject(with: Data(submitted.utf8)) as? NSDictionary
            else { return false }
            return lhs == rhs
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let live: Bool
        private var isLoaded = false
        private var queue = RenderQueue()
        private var throttle = LiveScoreRenderThrottle()
        private var isRendering = false
        private var scheduled: Task<Void, Never>?

        init(live: Bool) {
            self.live = live
        }

        deinit { scheduled?.cancel() }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            flush(in: webView)
        }

        func request(_ json: String, in webView: WKWebView) {
            queue.request(json)
            flush(in: webView)
        }

        private func flush(in webView: WKWebView) {
            guard isLoaded, queue.pending != nil, !isRendering, scheduled == nil else { return }
            if live {
                let now = ContinuousClock.now
                guard throttle.shouldRender(at: now) else {
                    let delay = throttle.remaining(at: now)
                    scheduled = Task { [weak self, weak webView] in
                        do { try await Task.sleep(for: delay) } catch { return }
                        guard let self, let webView else { return }
                        self.scheduled = nil
                        self.flush(in: webView)
                    }
                    return
                }
            }
            guard let json = queue.take() else { return }
            isRendering = true
            webView.callAsyncJavaScript(ScoreView.renderScript, arguments: ["json": json, "live": live],
                                        in: nil, in: .page) { [weak self, weak webView] _ in
                guard let self, let webView else { return }
                self.isRendering = false
                self.flush(in: webView)
            }
        }
    }

    // MARK: - HTML template

    /// 번들의 vexflow.js를 로드하고 renderScore(jsonStr) 함수를 노출하는 HTML.
    /// body 높이를 100%로 지정해 WKWebView 크기에 맞게 늘어남.
    /// 악보 SVG 폭이 가로를 초과하면 수평 스크롤 활성화.
    static let htmlTemplate: String = """
    <!DOCTYPE html>
    <html>
    <head>
      <meta charset="UTF-8">
      <style>
        * { box-sizing: border-box; margin: 0; padding: 0; }
        html, body { height: 100%; min-height: 140px; background: #ffffff; }
        body { padding: 4px 8px; overflow-x: auto; overflow-y: hidden; }
        html.live, html.live body { min-height: 0; overflow: hidden; }
        #score { display: inline-block; }
        #score svg { display: block; }
        #err { color: #c00; font: 11px/1.4 monospace; padding: 4px;
               white-space: pre-wrap; max-width: 500px; }
      </style>
    </head>
    <body>
      <div id="score"></div>
      <div id="err"></div>
      <script src="vexflow.js"></script>
      <script>
    (() => {
    const div = document.getElementById('score');
    const errDiv = document.getElementById('err');
    // Keep one SVG root and context per page. Staves, voices, and notes are frame-local.
    let renderer;

    function showLatestScore() {
      document.body.scrollLeft = document.body.scrollWidth;
    }
    function renderScore(jsonStr, live) {
      if (live && !document.documentElement.classList.contains('live')) {
        document.documentElement.classList.add('live');
        window.addEventListener('resize', showLatestScore);
      }
      errDiv.textContent = '';
      try {
        var data     = JSON.parse(jsonStr);
        var VF       = Vex.Flow;
        var measures = data.measures || [];
        if (measures.length === 0) {
          renderer = undefined;
          div.innerHTML = '<p style="color:#aaa;padding:12px;font:12px sans-serif">음표 없음</p>';
          return;
        }

        var meter = data.timeSignature;
        var signature = meter.numerator + '/' + meter.denominator;
        var beamGroups = VF.Beam.getDefaultBeamGroups(signature);

        // 레이아웃 계산 — 첫 소절은 클레프+박자표 포함으로 넓게
        var FIRST_W = live && measures.length === 1 ? Math.max(290, window.innerWidth - 36) : 290;
        var OTHER_W = 200;
        var H       = 128;
        var totalW  = FIRST_W + Math.max(0, measures.length - 1) * OTHER_W + 20;

        if (!renderer) {
          div.replaceChildren();
          renderer = new VF.Renderer(div, VF.Renderer.Backends.SVG);
        }
        renderer.resize(totalW, H);
        var ctx = renderer.getContext();
        ctx.clear();
        ctx.save();

        var x = 10;
        measures.forEach(function(measure, mi) {
          var isFirst = (mi === 0);
          var w       = isFirst ? FIRST_W : OTHER_W;

          var stave = new VF.Stave(x, 12, w - 10);
          if (isFirst) {
            if (!live || measure.notes.length > 0) { stave.addClef('treble'); }
            stave.addTimeSignature(signature);
          }
          stave.setContext(ctx).draw();

          function makeNote(n) {
            // The duration suffix sets rhythmic ticks. Dot modifiers draw the glyphs.
            var duration = n.duration;
            if (n.dots) {
              duration = n.isRest ? duration.slice(0, -1) + 'dr' : duration + 'd';
            }
            if (n.ghost) {
              return new VF.GhostNote({ duration: duration.replace('r', '') });
            }
            var sn = new VF.StaveNote({
              clef:     'treble',
              keys:     n.keys,
              duration: duration
            });

            if (n.pending) {
              var style = { fillStyle: '#777', strokeStyle: '#777' };
              sn.setStyle(style);
              sn.setStemStyle(style);
              sn.setLedgerLineStyle(style);
            }
            // 임시표
            if (VF.Accidental && Array.isArray(n.accidentals)) {
              n.accidentals.forEach(function(acc, i) {
                if (acc) { sn.addModifier(new VF.Accidental(acc), i); }
              });
            }

            // 점음표 — VexFlow 4 번들 API: StaveNote.addDotToAll()
            // (VF.Dot.buildAndAttach 는 이 빌드에 존재하지 않음)
            if (n.dots && n.dots > 0) {
              sn.addDotToAll();
            }

            return sn;
          }

          var noteObjs = (measure.notes || []).map(makeNote);
          if (noteObjs.length > 0) {
            var beams = VF.Beam.generateBeams(noteObjs, { groups: beamGroups });
            var voice = new VF.Voice({ num_beats: meter.numerator, beat_value: meter.denominator }).setStrict(false);
            voice.addTickables(noteObjs);
            var innerW = w - (isFirst ? 95 : 25);
            var voices = [voice];
            (measure.additionalVoices || []).forEach(function(notes) {
              var extra = new VF.Voice({ num_beats: meter.numerator, beat_value: meter.denominator }).setStrict(false);
              extra.addTickables(notes.map(makeNote));
              voices.push(extra);
            });
            new VF.Formatter().joinVoices(voices).format(voices, innerW);
            voices.forEach(function(v) { v.draw(ctx, stave); });
            beams.forEach(function(beam) { beam.setContext(ctx).draw(); });
          }

          x += w;
        });
        ctx.restore();
        if (live) { showLatestScore(); }
      } catch(e) {
        // An interrupted draw can leave the context's group or style stack unbalanced.
        renderer = undefined;
        errDiv.textContent = 'ScoreView error: ' + e.message;
        console.error(e);
      }
    }
    window.renderScore = renderScore;
    })();
      </script>
    </body>
    </html>
    """
}
