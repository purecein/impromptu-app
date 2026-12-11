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
    private var fileJSON: String? = nil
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

    init(fileJSON: String) {
        self.init(events: [], bpm: 120)
        self.fileJSON = fileJSON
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
        fileJSON ?? liveJSON ?? ScoreRenderer.buildJSON(events: events, bpm: bpm, timeSignature: timeSignature)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.request(json, in: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        webView.navigationDelegate = nil
        webView.stopLoading()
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

        func stop() {
            isLoaded = false
            scheduled?.cancel()
            scheduled = nil
            queue = RenderQueue()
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

    private static func escapedHTMLText(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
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
        body { padding: 4px 8px; overflow: auto; }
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
      <template id="empty-score-message"><p style="color:#aaa;padding:12px;font:12px sans-serif">\(escapedHTMLText(String(localized: "score.render.no_notes")))</p></template>
      <template id="score-render-error">\(escapedHTMLText(String(localized: "score.render.error")))</template>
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
    const grandStaffInset = 24;
    const grandStaffSpacing = 110;

    function makeNote(VF, n, stem, clef) {
      const duration = n.dots
        ? (n.isRest ? n.duration.slice(0, -1) + 'dr' : n.duration + 'd')
        : n.duration;
      if (n.ghost) {
        const ghost = new VF.GhostNote({ duration: duration.replace('r', '') });
        if (n.tickOverride) { ghost.getTicks().set(n.tickOverride * VF.RESOLUTION, 1920).simplify(); }
        return ghost;
      }
      const note = new VF.StaveNote({
        clef, keys: n.isRest && clef === 'bass' ? ['d/3'] : n.keys, duration: duration,
        stem_direction: stem
      });
      if (n.tickOverride) { note.getTicks().set(n.tickOverride * VF.RESOLUTION, 1920).simplify(); }
      if (n.pending) {
        const style = { fillStyle: '#777', strokeStyle: '#777' };
        note.setStyle(style);
        note.setStemStyle(style);
        note.setLedgerLineStyle(style);
      }
      n.accidentals.forEach((acc, i) => {
        if (acc) { note.addModifier(new VF.Accidental(acc), i); }
      });
      if (n.dots) { note.addDotToAll(); }
      return note;
    }

    function prepareStaff(VF, measure, meter, beamGroups, clef) {
      const voices = [], beams = [], endpoints = [];
      const slots = [measure.notes, ...(measure.additionalVoices || [])];
      slots.forEach((notes, index) => {
        if (notes.length === 0) { return; }
        const stem = index % 2 ? -1 : 1;
        const objects = notes.map(n => makeNote(VF, n, stem, clef));
        const beamOptions = { groups: beamGroups };
        if (slots.length > 1) { beamOptions.stem_direction = stem; }
        beams.push(...VF.Beam.generateBeams(objects, beamOptions));
        notes.forEach((n, i) => {
          if (n.tieIn != null || n.tieOut != null) {
            endpoints.push({ in: n.tieIn, out: n.tieOut, note: objects[i],
                             indices: n.keys.map((_, j) => j) });
          }
        });
        voices.push(new VF.Voice({ num_beats: meter.numerator, beat_value: meter.denominator })
          .setStrict(false).addTickables(objects));
      });
      return { voices, beams, endpoints, clef };
    }

    function prepareMeasure(VF, data, index, groups) {
      const staves = [prepareStaff(VF, data.measures[index], data.timeSignature, groups, 'treble')];
      if (data.bassMeasures) {
        staves.push(prepareStaff(VF, data.bassMeasures[index], data.timeSignature, groups, 'bass'));
      }
      const voices = staves.flatMap(staff => staff.voices);
      const formatter = new VF.Formatter();
      staves.forEach(staff => {
        if (staff.voices.length) { formatter.joinVoices(staff.voices); }
      });
      return { staves, voices, formatter };
    }

    function staffExtents(VF, staff) {
      let above = 0, below = 0;
      staff.voices.forEach(voice => voice.getTickables().forEach(note => {
        if (!(note instanceof VF.StaveNote) || note.isRest()) { return; }
        note.getKeyProps().forEach(({ line }) => {
          above = Math.max(above, (line - 4) * 10);
          below = Math.max(below, -line * 10);
        });
      }));
      return { above, below };
    }

    function measureMusic(VF, prepared, forPDF = false) {
      const minimum = forPDF ? 125 : 140;
      if (!prepared.voices.length) { return { width: minimum, above: 0, below: 0, inner: 0 }; }
      const suggestedWidth = prepared.formatter.preCalculateMinTotalWidth(prepared.voices);
      // PDF packing uses the measured tick contexts before the variation padding.
      const width = forPDF ? prepared.formatter.getMinTotalWidth() : suggestedWidth;
      const [treble, bass] = prepared.staves.map(staff => staffExtents(VF, staff));
      const padding = forPDF ? 5 + VF.Stave.defaultPadding + 7 : 42;
      return { width: Math.ceil(Math.max(minimum, width + padding)),
               above: treble.above, below: bass ? bass.below : treble.below,
               inner: bass ? treble.below + bass.above : 0 };
    }

    function drawSystem(VF, ctx, data, widths, x, y, drawClef, drawMeter, prepared, staffSpacing, endBarType) {
      const meter = data.timeSignature;
      const signature = meter.numerator + '/' + meter.denominator;
      const outstanding = prepared[0].staves.map(() => new Map());
      if (staffSpacing) { x += grandStaffInset; }
      function drawTie(first, last) {
        const tie = new VF.StaveTie({
          first_note: first?.note, last_note: last?.note,
          first_indices: (first || last).indices, last_indices: (last || first).indices
        });
        if (!first) { tie.render_options.first_x_shift = -8; }
        tie.setContext(ctx).draw();
      }

      widths.forEach((width, index) => {
        const closesSystem = endBarType !== undefined && index === widths.length - 1;
        const { staves, voices, formatter } = prepared[index];
        const geometryWidth = width - (closesSystem ? 1 : 0) - (index === 0 && staffSpacing ? grandStaffInset : 0);
        const drawn = staves.map(({ clef }, staff) => {
          const stave = new VF.Stave(x, y + staff * staffSpacing, geometryWidth);
          if (closesSystem) { stave.setEndBarType(endBarType); }
          if (index === 0) {
            if (drawClef) { stave.addClef(clef); }
            if (drawMeter) { stave.addTimeSignature(signature); }
          }
          stave.setContext(ctx).draw();
          return stave;
        });
        if (staffSpacing) {
          const [top, bottom] = drawn;
          const connector = VF.StaveConnector.type;
          const connect = type => new VF.StaveConnector(top, bottom).setType(type).setContext(ctx).draw();
          if (index === 0) {
            connect(connector.BRACE);
            connect(connector.SINGLE_LEFT);
          }
          connect(closesSystem && endBarType === VF.Barline.type.END
            ? connector.BOLD_DOUBLE_RIGHT : connector.SINGLE_RIGHT);
          const start = Math.max(top.getNoteStartX(), bottom.getNoteStartX());
          drawn.forEach(stave => stave.setNoteStartX(start));
        }
        if (voices.length) {
          formatter.formatToStave(voices, drawn[0]);
          staves.forEach(({ voices, beams, endpoints }, staff) => {
            const ties = outstanding[staff];
            voices.forEach(voice => voice.draw(ctx, drawn[staff]));
            beams.forEach(beam => beam.setContext(ctx).draw());
            endpoints.forEach(endpoint => {
              if (endpoint.in != null) {
                drawTie(ties.get(endpoint.in), endpoint);
                ties.delete(endpoint.in);
              }
              if (endpoint.out != null) { ties.set(endpoint.out, endpoint); }
            });
          });
        }
        x += geometryWidth;
      });
      outstanding.forEach(ties => ties.forEach(endpoint => drawTie(endpoint, undefined)));
    }

    function renderScore(jsonStr, live) {
      if (live && !document.documentElement.classList.contains('live')) {
        document.documentElement.classList.add('live');
        window.addEventListener('resize', showLatestScore);
      }
      errDiv.textContent = '';
      try {
        const data = JSON.parse(jsonStr);
        const VF = Vex.Flow;
        if (!data.measures.length) {
          renderer = undefined;
          div.innerHTML = document.getElementById('empty-score-message').innerHTML;
          return;
        }
        const meter = data.timeSignature;
        const groups = VF.Beam.getDefaultBeamGroups(meter.numerator + '/' + meter.denominator);
        const prepared = data.measures.map((_, index) => prepareMeasure(VF, data, index, groups));
        const metrics = prepared.map(measure => measureMusic(VF, measure));
        const widths = metrics.map((measure, i) => {
          const minimum = i === 0
            ? (live && prepared.length === 1 ? Math.max(290, window.innerWidth - 36) : 290)
            : 200;
          return Math.max(minimum, measure.width + (i === 0 ? 80 : 0))
            + (i === 0 && data.bassMeasures ? grandStaffInset : 0);
        });

        if (!renderer) {
          div.replaceChildren();
          renderer = new VF.Renderer(div, VF.Renderer.Backends.SVG);
        }
        const above = live ? 0 : metrics.reduce((height, measure) => Math.max(height, measure.above), 0);
        const below = live ? 0 : metrics.reduce((height, measure) => Math.max(height, measure.below), 0);
        const spacing = data.bassMeasures
          ? grandStaffSpacing + metrics.reduce((height, measure) => Math.max(height, measure.inner), 0)
          : 0;
        renderer.resize(widths.reduce((sum, width) => sum + width, 0) + 20, 128 + above + below + spacing);
        const ctx = renderer.getContext();
        ctx.clear();
        drawSystem(VF, ctx, data, widths, 10, 12 + above, !live || data.measures[0].notes.length > 0,
                   true, prepared, spacing);
        if (live) { showLatestScore(); }
      } catch (e) {
        // An interrupted draw can leave the context's group or style stack unbalanced.
        renderer = undefined;
        errDiv.textContent = document.getElementById('score-render-error').content.textContent + ' ' + e.message;
        console.error(e);
      }
    }

    // The export web view alone calls these functions. It holds one page of SVG at a time.
    let pdfScore, pdfGroups;
    window.prepareScorePDF = (json) => {
      pdfScore = JSON.parse(json);
      const VF = Vex.Flow;
      const meter = pdfScore.timeSignature;
      const signature = meter.numerator + '/' + meter.denominator;
      pdfGroups = VF.Beam.getDefaultBeamGroups(signature);
      if (!pdfScore.measures.length) { pdfScore.measures = [{ notes: [] }]; }
      const clefs = (pdfScore.bassMeasures ? ['treble', 'bass'] : ['treble'])
        .map(clef => new VF.Stave(0, 0, 200).addClef(clef));
      const inset = pdfScore.bassMeasures ? grandStaffInset : 0;
      const clefWidth = Math.max(...clefs.map(stave => stave.getNoteStartX() - 5)) + inset;
      const signatureWidth = Math.max(...clefs.map(stave => stave.addTimeSignature(signature).getNoteStartX() - 5)) + inset;
      const measures = pdfScore.measures.map((_, index) =>
        measureMusic(VF, prepareMeasure(VF, pdfScore, index, pdfGroups), true));
      return JSON.stringify({ clefWidth: Math.ceil(clefWidth),
                              firstHeaderWidth: Math.ceil(signatureWidth), measures,
                              staffSpacing: pdfScore.bassMeasures ? grandStaffSpacing : 0 });
    };

    window.renderScorePDFPage = (page, title, pageWidth, pageHeight, margin) => {
      const VF = Vex.Flow;
      document.body.style.cssText = 'padding:0;overflow:hidden';
      div.style.cssText = 'display:block;position:relative;width:' + pageWidth + 'px;height:' + pageHeight + 'px';
      div.replaceChildren();
      if (title !== null) {
        const heading = document.createElement('h1');
        heading.textContent = title;
        heading.style.cssText = 'position:absolute; top:' + margin + 'px; left:' + margin +
          'px; right:' + margin + 'px; font:600 17px/24px system-ui; ' +
          'white-space:nowrap; overflow:hidden; text-overflow:ellipsis';
        div.appendChild(heading);
      }
      page.forEach(system => {
        const host = document.createElement('div');
        host.style.cssText = 'position:absolute; left:' + margin + 'px; top:' + system.y + 'px';
        div.appendChild(host);
        const nativeWidth = system.widths.reduce((sum, width) => sum + width, 0);
        const { width, height, scale } = system;
        const pageRenderer = new VF.Renderer(host, VF.Renderer.Backends.SVG);
        // Size the SVG viewport in page coordinates. VexFlow geometry stays in viewBox units.
        pageRenderer.resize(width, height);
        const svg = host.firstElementChild;
        host.style.width = svg.style.width = width + 'px';
        host.style.height = svg.style.height = height + 'px';
        svg.setAttribute('viewBox', '0 0 ' + nativeWidth + ' ' + height / scale);
        const prepared = system.widths.map((_, i) => prepareMeasure(VF, pdfScore, system.start + i, pdfGroups));
        const endBarType = system.endBarline === 'end' ? VF.Barline.type.END : VF.Barline.type.SINGLE;
        drawSystem(VF, pageRenderer.getContext(), pdfScore, system.widths,
                   0, system.above, true, system.start === 0, prepared, system.staffSpacing, endBarType);
      });
      return true;
    };
    window.renderScore = renderScore;
    })();
      </script>
    </body>
    </html>
    """
}

/// Packs whole measures into systems, then whole systems into pages.
enum ScorePDFLayout {
    static let width = 595.28
    static let height = 841.89
    static let margin = 36.0
    static let titleHeight = 34.0

    // A 40-unit VexFlow staff prints 28pt tall with its notes and spacing scaled together.
    private static let printScale = 0.7
    private static let baseSystemHeight = 140.0

    struct Metrics: Decodable {
        let clefWidth: Double
        let firstHeaderWidth: Double
        let measures: [Measure]
        var staffSpacing: Double? = nil
    }

    struct Measure: Decodable {
        let width: Double
        let above: Double
        let below: Double
        var inner: Double? = nil
    }

    struct System: Encodable {
        enum EndBarline: String, Encodable {
            case single, end
        }

        let start: Int
        let widths: [Double]
        let y: Double
        let above: Double
        let staffSpacing: Double
        let scale: Double
        let width: Double
        let height: Double
        let endBarline: EndBarline
    }

    static func pages(
        for metrics: Metrics, width: Double = width, height: Double = height
    ) -> [[System]] {
        let availableWidth = width - 2 * margin
        let bottom = height - margin
        let availableHeight = bottom - margin
        guard availableWidth > 0, availableHeight > titleHeight, !metrics.measures.isEmpty else { return [] }
        let lineWidth = availableWidth / printScale

        var pages: [[System]] = [[]]
        var y = margin + titleHeight
        var start = 0
        while start < metrics.measures.count {
            let header = start == 0 ? metrics.firstHeaderWidth : metrics.clefWidth
            var widths = [metrics.measures[start].width + header]
            var usedWidth = widths[0]
            var above = metrics.measures[start].above
            var below = metrics.measures[start].below
            var inner = metrics.measures[start].inner ?? 0
            for measure in metrics.measures.dropFirst(start + 1) {
                guard usedWidth + measure.width <= lineWidth else { break }
                widths.append(measure.width)
                usedWidth += measure.width
                above = max(above, measure.above)
                below = max(below, measure.below)
                inner = max(inner, measure.inner ?? 0)
            }
            let next = start + widths.count
            let isLast = next == metrics.measures.count
            // A single unusually dense measure or a tall system can shrink as a unit.
            let staffSpacing = (metrics.staffSpacing ?? 0) + inner
            let nativeHeight = baseSystemHeight + above + below + staffSpacing
            let maxHeight = start == 0 ? availableHeight - titleHeight : availableHeight
            let scale = min(printScale, availableWidth / usedWidth, maxHeight / nativeHeight)
            if !isLast {
                let expansion = max(1, availableWidth / (usedWidth * scale))
                widths = widths.map { $0 * expansion }
            }
            let systemWidth = isLast ? min(availableWidth, usedWidth * scale) : availableWidth
            let systemHeight = min(maxHeight, nativeHeight * scale)
            if systemHeight > bottom - y && !pages[pages.count - 1].isEmpty {
                pages.append([])
                y = margin
            }
            pages[pages.count - 1].append(System(start: start, widths: widths, y: y, above: 12 + above,
                                                 staffSpacing: staffSpacing, scale: scale,
                                                 width: systemWidth, height: systemHeight,
                                                 endBarline: isLast ? .end : .single))
            start = next
            y += systemHeight
        }
        return pages
    }
}

@MainActor
final class ScorePDFExporter: NSObject, WKNavigationDelegate, ScorePDFExporting {
    private var webView: WKWebView?
    private var finishNavigation: ((Result<Void, any Error>) -> Void)?
    private var failPending: ((any Error) -> Void)?

    static func pdf(json: String, title: String) async throws -> Data {
        let exporter = ScorePDFExporter()
        return try await withTaskCancellationHandler {
            try await exporter.pdf(json: json, title: title)
        } onCancel: {
            Task { @MainActor in exporter.cancel() }
        }
    }

    func pdf(json: String, title: String) async throws -> Data {
        try Task.checkCancellation()
        let size = CGSize(width: ScorePDFLayout.width, height: ScorePDFLayout.height)
        let rect = CGRect(origin: .zero, size: size)
        // WebKit can round its capture rectangle to whole pixels. Keep that rounding
        // outside the A4 layout, then place the capture against the top-left of A4.
        let captureRect = rect.integral
        configureWebView(frame: captureRect)
        defer { cancel() }

        let _: Void = try await runWebKit { webView, finish in
            self.finishNavigation = finish
            if webView.loadHTMLString(ScoreView.htmlTemplate, baseURL: Bundle.main.resourceURL) == nil {
                self.navigationFinished(.failure(CocoaError(.fileReadUnknown)))
            }
        }
        let result: Any = try await runWebKit { webView, finish in
            webView.callAsyncJavaScript("return window.prepareScorePDF(json);",
                                        arguments: ["json": json], in: nil, in: .page,
                                        completionHandler: finish)
        }
        guard let encoded = result as? String else { throw CocoaError(.fileReadCorruptFile) }
        let metrics = try JSONDecoder().decode(ScorePDFLayout.Metrics.self, from: Data(encoded.utf8))
        let pages = ScorePDFLayout.pages(for: metrics)
        let output = NSMutableData()
        var mediaBox = rect
        guard !pages.isEmpty, let consumer = CGDataConsumer(data: output),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let config = WKPDFConfiguration()
        config.rect = captureRect
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let layout = try JSONEncoder().encode(page)
            let _: Any = try await runWebKit { webView, finish in
                webView.callAsyncJavaScript(
                    "return window.renderScorePDFPage(JSON.parse(layout), title, width, height, margin);",
                    arguments: ["layout": String(decoding: layout, as: UTF8.self),
                                "title": index == 0 ? title as Any : NSNull(),
                                "width": rect.width, "height": rect.height, "margin": ScorePDFLayout.margin],
                    in: nil, in: .page, completionHandler: finish
                )
            }
            let data: Data = try await runWebKit { webView, finish in
                webView.createPDF(configuration: config, completionHandler: finish)
            }
            guard let provider = CGDataProvider(data: data as CFData),
                  let rendered = CGPDFDocument(provider), rendered.numberOfPages == 1,
                  let renderedPage = rendered.page(at: 1) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let captureBox = renderedPage.getBoxRect(.mediaBox)
            guard captureBox.width > 0, captureBox.height > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            context.beginPDFPage(nil)
            context.saveGState()
            context.translateBy(x: 0, y: rect.height - captureRect.height)
            context.scaleBy(x: captureRect.width / captureBox.width, y: captureRect.height / captureBox.height)
            context.translateBy(x: -captureBox.minX, y: -captureBox.minY)
            context.drawPDFPage(renderedPage)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        try Task.checkCancellation()
        return output as Data
    }

    private func configureWebView(frame: CGRect) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.pageZoom = 1
        webView.appearance = NSAppearance(named: .aqua)
        webView.navigationDelegate = self
        self.webView = webView
    }

    func cancel() {
        finishNavigation = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        failPending?(CancellationError())
    }

    // WebKit's async methods do not cancel their callbacks. Only the exporter owns
    // the view across suspension, so closing can drop it and resume the task at once.
    private func runWebKit<Value>(
        _ start: (WKWebView, @escaping @MainActor @Sendable (Result<Value, any Error>) -> Void) -> Void
    ) async throws -> Value {
        try Task.checkCancellation()
        let value: Value = try await withCheckedThrowingContinuation { continuation in
            guard let webView else {
                continuation.resume(throwing: CancellationError())
                return
            }
            let finish: @MainActor @Sendable (Result<Value, any Error>) -> Void = { [weak self] result in
                guard let self, self.failPending != nil else { return }
                self.failPending = nil
                continuation.resume(with: result)
            }
            failPending = { finish(.failure($0)) }
            start(webView, finish)
        }
        try Task.checkCancellation()
        return value
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationFinished(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        navigationFinished(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: any Error) {
        navigationFinished(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishNavigation = nil
        failPending?(CocoaError(.fileReadUnknown))
    }

    private func navigationFinished(_ result: Result<Void, any Error>) {
        let finish = finishNavigation
        finishNavigation = nil
        finish?(result)
    }
}
