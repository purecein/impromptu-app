import Foundation
import PDFKit
import Testing
import WebKit
@testable import Impromptu

struct MusicXMLWriterTests {
    @Test func fourMeasuresPreserveScoreAndTieAcrossBarline() throws {
        let events = notes([
            (48, 0, 720), (61, 0, 720),
            (67, 1680, 2160), (69, 1680, 2160),
            (72, 5760, 6240)
        ])
        let title = "연주 & <take> \"1\"' >"
        let document = try score(events, meter: .init(numerator: 4, denominator: 4), bpm: 96, title: title)

        #expect(try values(document, "/score-partwise/@version") == ["3.1"])
        #expect(try values(document, "//movement-title") == [title])
        #expect(try document.nodes(forXPath: "/score-partwise/part").count == 1)
        #expect(try values(document, "//measure/@number") == ["1", "2", "3", "4"])
        #expect(try values(document, "//time/beats") == ["4"])
        #expect(try values(document, "//time/beat-type") == ["4"])
        #expect(try values(document, "//key/fifths") == ["0"])
        #expect(try values(document, "//staves") == ["2"])
        #expect(try values(document, "//clef/@number") == ["1", "2"])
        #expect(try values(document, "//clef/sign") == ["G", "F"])
        #expect(try values(document, "//clef/line") == ["2", "4"])
        #expect(try values(document, "//sound/@tempo") == ["96"])
        #expect(try document.nodes(forXPath: "//note/chord").count == 3)
        #expect(try values(document, "//note[pitch/octave='3']/staff") == ["1"])
        #expect(try values(document, "//note[pitch/alter='1']/accidental") == ["sharp"])
        #expect(try document.nodes(forXPath: "//note[pitch][type='quarter']/dot").count == 2)
        #expect(try document.nodes(forXPath: "//note[staff='2'][pitch]").isEmpty)

        for (measure, type) in [(1, "start"), (2, "stop")] {
            let tied = "//measure[@number='\(measure)']/note[tie/@type='\(type)'][notations/tied/@type='\(type)']"
            #expect(try values(document, tied + "/pitch/step") == ["G", "A"])
            #expect(try values(document, tied + "/duration") == ["240", "240"])
        }
        #expect(try document.nodes(forXPath: "//note/tie").count == 4)
        #expect(try document.nodes(forXPath: "//note/notations/tied").count == 4)
        try expectFullMeasures(document, beats: 4)
    }

    @Test func waltzSplitsSustainAtTheThreeQuarterBoundary() throws {
        let document = try score(notes([(60, 1200, 1680), (65, 1560, 1800)]),
                                 meter: .init(numerator: 3, denominator: 4))
        #expect(try values(document, "//time/beats") == ["3"])
        #expect(try values(document, "//time/beat-type") == ["4"])
        #expect(try values(document, "//measure/@number") == ["1", "2"])
        #expect(try values(document, "//note[tie]/duration") == ["240", "240"])
        #expect(try values(document, "//note[tie]/voice") == ["1", "1"])
        #expect(try values(document, "//measure[2]/note[pitch/step='F']/voice") == ["3"])
        #expect(try values(document, "//measure[2]/forward/duration") == ["120", "1080"])
        try expectFullMeasures(document, beats: 3, primaryVoiceOnly: true)
    }

    @Test func lowestMIDIPitchesUseValidMusicXMLOctaves() throws {
        let document = try score(notes([(0, 0, 480), (1, 0, 480)]),
                                 meter: .init(numerator: 4, denominator: 4))
        #expect(try values(document, "//note/pitch/step") == ["C", "C"])
        #expect(try values(document, "//note/pitch/octave") == ["0", "0"])
        #expect(try values(document, "//note/pitch/alter") == ["-12", "-11"])
    }

    @Test func cleanedChordsAndTiesStayOnTheirAssignedStaves() throws {
        let file = try MIDIFileReader.parse(data: MIDIFileWriter.buildSMFFromTicks(
            tickEvents: notes([(43, 1680, 2160), (72, 1680, 2160), (76, 1680, 2160)]),
            ppqn: 480, bpm: 120
        ))
        let staves = try #require(ScoreRenderer.cleanedStaves(from: file, grid: .eighth))
        let treble = try #require(staves[.right])
        let bass = try #require(staves[.left])
        let xml = MusicXMLWriter.xml(for: treble, bass: bass, title: "Two hands")
        let document = try XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever])

        #expect(try values(document, "//note[pitch][staff='1']/pitch/step") == ["C", "E", "C", "E"])
        #expect(try values(document, "//note[pitch][staff='2']/pitch/step") == ["G", "G"])
        #expect(try values(document, "//note[pitch][staff='2']/voice") == ["2", "2"])
        #expect(try values(document, "//note[staff='2']/tie/@type") == ["start", "stop"])
        #expect(try values(document, "//note[staff='1']/tie/@type") == ["start", "start", "stop", "stop"])
        try expectFullMeasures(document, beats: 4, primaryVoiceOnly: true)
    }

    private func score(
        _ events: [TickedMIDIEvent], meter: TimeSignature, bpm: Int = 120, title: String = "Take"
    ) throws -> XMLDocument {
        let score = ScoreRenderer.quantizedScore(events: events, bpm: bpm, timeSignature: meter)
        let xml = MusicXMLWriter.xml(for: score, title: title)
        return try XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever])
    }

    private func notes(_ spans: [(note: UInt8, start: UInt32, end: UInt32)]) -> [TickedMIDIEvent] {
        spans.flatMap { span -> [TickedMIDIEvent] in
            [
                .init(event: .noteOn(channel: 0, note: span.note, velocity: 90), absoluteTick: span.start),
                .init(event: .noteOff(channel: 0, note: span.note), absoluteTick: span.end)
            ]
        }.sorted { $0.absoluteTick < $1.absoluteTick }
    }

    private func values(_ node: XMLNode, _ xpath: String) throws -> [String] {
        try node.nodes(forXPath: xpath).compactMap(\.stringValue)
    }

    private func expectFullMeasures(
        _ document: XMLDocument, beats: Int, primaryVoiceOnly: Bool = false
    ) throws {
        let divisions = try #require(Int(values(document, "//divisions").first ?? ""))
        let barTicks = divisions * beats
        for measure in try document.nodes(forXPath: "//measure") {
            for staff in 1...2 {
                let voiceFilter = primaryVoiceOnly ? "[voice='\(staff)']" : ""
                let duration = try values(measure, "./note[staff='\(staff)']\(voiceFilter)[not(chord)]/duration")
                #expect(duration.compactMap { Int($0) }.reduce(0, +) == barTicks)
            }
            let backups = try values(measure, "./backup/duration")
            #expect(!backups.isEmpty && backups.allSatisfy { Int($0) == barTicks })
        }
    }
}

struct ScorePDFLayoutTests {
    private let standard = ScorePDFLayout.Measure(width: 160, above: 0, below: 0)

    @Test func laysOutWholeMeasuresAndWholeSystemsAcrossPages() {
        let bodyWidth = ScorePDFLayout.width - 2 * ScorePDFLayout.margin
        let measures = (0..<25).map { index in
            ScorePDFLayout.Measure(width: Double(120 + index % 5 * 20), above: 0,
                                   below: index.isMultiple(of: 4) ? 20 : 0)
        }
        let metrics = ScorePDFLayout.Metrics(clefWidth: 25, firstHeaderWidth: 55,
                                             measures: measures)
        let pages = ScorePDFLayout.pages(for: metrics)
        let systems = pages.flatMap { $0 }
        #expect((1...2).contains(pages.count))
        #expect(systems.flatMap { $0.start..<($0.start + $0.widths.count) } == Array(measures.indices))
        #expect(pages.first?.first?.y == ScorePDFLayout.margin + ScorePDFLayout.titleHeight)
        #expect(pages.dropFirst().allSatisfy { $0.first?.y == ScorePDFLayout.margin })
        #expect(systems.last?.endBarline == .end)
        #expect(systems.last.map { $0.widths.reduce(0, +) * $0.scale < bodyWidth } == true)
        for system in systems.dropLast() {
            #expect((3...5).contains(system.widths.count))
            #expect(abs(system.widths.reduce(0, +) * system.scale - bodyWidth) < 0.0001)
            #expect(system.endBarline == .single)
        }
        for system in systems {
            #expect(abs(system.widths.reduce(0, +) * system.scale - system.width) < 0.0001)
            #expect(ScorePDFLayout.margin + system.width <= ScorePDFLayout.width - ScorePDFLayout.margin)
            #expect(system.y + system.height <= ScorePDFLayout.height - ScorePDFLayout.margin)
            let firstHeader = system.start == 0 ? metrics.firstHeaderWidth : metrics.clefWidth
            let expansion = system.widths[0] / (measures[system.start].width + firstHeader)
            for (offset, width) in system.widths.enumerated() {
                let minimum = measures[system.start + offset].width + (offset == 0 ? firstHeader : 0)
                #expect(width >= minimum)
                #expect(abs(width - minimum * expansion) < 0.0001)
            }
        }
        for page in pages {
            if let last = page.last {
                #expect(last.y + last.height <= ScorePDFLayout.height - ScorePDFLayout.margin)
            }
            for (previous, next) in zip(page, page.dropFirst()) {
                #expect(previous.y + previous.height <= next.y)
            }
        }
        let plainPages = ScorePDFLayout.pages(for: .init(clefWidth: 25, firstHeaderWidth: 55,
                                                         measures: Array(repeating: standard, count: 80)))
        #expect(plainPages.count > 1)
        #expect(plainPages.dropLast().allSatisfy { (7...9).contains($0.count) })
    }

    @Test func grandStaffHeightPacksWholeSystemsInsideBothMargins() {
        let measures = (0..<24).map { index in
            ScorePDFLayout.Measure(width: 210, above: 12, below: 16, inner: index == 0 ? 30 : 0)
        }
        let plain = ScorePDFLayout.pages(for: .init(clefWidth: 25, firstHeaderWidth: 55, measures: measures.map {
            .init(width: $0.width, above: $0.above, below: $0.below)
        }))
        let grand = ScorePDFLayout.pages(for: .init(clefWidth: 49, firstHeaderWidth: 79,
                                                    measures: measures, staffSpacing: 110))
        #expect(grand.count > plain.count)
        #expect(grand.first?.first?.staffSpacing == 140)
        #expect(grand.last?.last?.staffSpacing == 110)
        let systems = grand.flatMap { $0 }
        #expect(systems.flatMap { $0.start..<($0.start + $0.widths.count) } == Array(measures.indices))
        #expect(systems.dropLast().allSatisfy { $0.endBarline == .single && $0.widths.count > 1 })
        #expect(systems.last?.endBarline == .end)
        for page in grand {
            for system in page {
                #expect(system.y >= ScorePDFLayout.margin)
                #expect(system.y + system.height <= ScorePDFLayout.height - ScorePDFLayout.margin)
                #expect(system.width <= ScorePDFLayout.width - 2 * ScorePDFLayout.margin)
            }
            for (previous, next) in zip(page, page.dropFirst()) {
                #expect(previous.y + previous.height <= next.y)
            }
        }
    }

    @Test func narrowPaperAndOversizeMeasureScaleWithoutSplitting() throws {
        let oversize = ScorePDFLayout.Measure(width: 825, above: 40, below: 60)
        let metrics = ScorePDFLayout.Metrics(clefWidth: 25, firstHeaderWidth: 55,
                                             measures: [oversize, standard, standard])
        let pages = ScorePDFLayout.pages(for: metrics, width: 260, height: 330)
        let systems = pages.flatMap { $0 }
        #expect(pages.count == 2)
        #expect(systems.map(\.start) == [0, 1, 2])
        #expect(systems.map { $0.widths.count } == [1, 1, 1])
        let first = try #require(systems.first)
        #expect(first.scale < 1)
        #expect(first.widths == [880])
        #expect(abs(first.widths[0] * first.scale - 188) < 0.0001)
        #expect(first.above == 52)
    }
}

struct ScorePDFExportTests {
    @MainActor
    @Test func closingExportReleasesWebViewAndIgnoresLateSuccess() async throws {
        let exporter = SuspendedExporter()
        exporter.webView = WKWebView(frame: .zero)
        let webView = { [weak view = exporter.webView] in view }
        let controller = ScorePDFExportController(makeExporter: { exporter })
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
        defer { try? FileManager.default.removeItem(at: destination) }
        var completions = 0
        controller.start(json: "score", title: "Take") { result in
            completions += 1
            if let data = try? result.get() { try? data.write(to: destination, options: .atomic) }
        }
        let task = try #require(controller.task)
        await exporter.waitUntilStarted()

        controller.close()
        #expect(task.isCancelled)
        #expect(!controller.isExporting)
        #expect(exporter.cancelCount == 1)
        #expect(webView() == nil)
        exporter.finish()
        await task.value
        #expect(completions == 0)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @MainActor
    @Test func inProgressExportIgnoresSecondRequest() async throws {
        let exporter = SuspendedExporter()
        var requests = 0
        let controller = ScorePDFExportController {
            requests += 1
            return exporter
        }
        var completions = 0
        controller.start(json: "first", title: "Take") { _ in completions += 1 }
        let task = try #require(controller.task)
        await exporter.waitUntilStarted()
        controller.start(json: "second", title: "Take") { _ in completions += 1 }
        #expect(controller.isExporting)
        #expect(requests == 1)
        exporter.finish()
        await task.value
        #expect(completions == 1)
        #expect(!controller.isExporting)
    }

    @MainActor
    @Test func fileScoreRefreshDuringConversionDoesNotPresentSaveSheet() async throws {
        let state = FileScoreState()
        func file(meter: TimeSignature) throws -> MIDIParseResult {
            try MIDIFileReader.parse(data: MIDIFileWriter.buildSMF(
                events: [], startHostTime: 0, bpm: 120, timeSignature: meter
            ))
        }
        state.load(try file(meter: .init(numerator: 4, denominator: 4)))
        let json = try #require(state.presentation?.json)
        let generation = state.generation
        let exporter = SuspendedExporter()
        let controller = ScorePDFExportController(makeExporter: { exporter })
        var saveSheetPresentations = 0
        controller.start(json: json, title: "Take", isCurrent: { state.generation == generation }) { result in
            if case .success = result { saveSheetPresentations += 1 }
        }
        let task = try #require(controller.task)
        await exporter.waitUntilStarted()
        state.load(try file(meter: .init(numerator: 3, denominator: 4)))
        #expect(state.generation > generation)
        exporter.finish()
        await task.value
        #expect(!controller.isExporting)
        #expect(saveSheetPresentations == 0)
    }

    @MainActor
    private final class SuspendedExporter: ScorePDFExporting {
        var webView: WKWebView?
        private(set) var cancelCount = 0
        private let started = AsyncStream<Void>.makeStream()
        private var pending: CheckedContinuation<Data, Never>?

        func pdf(json: String, title: String) async throws -> Data {
            await withCheckedContinuation { continuation in
                pending = continuation
                started.continuation.yield(())
            }
        }

        func waitUntilStarted() async {
            var iterator = started.stream.makeAsyncIterator()
            _ = await iterator.next()
        }

        func cancel() {
            cancelCount += 1
            webView = nil
        }

        func finish() {
            pending?.resume(returning: Data("PDF".utf8))
            pending = nil
            started.continuation.finish()
        }
    }

    @MainActor
    @Test func exportedPagesKeepScoreInkInsideA4Margins() async throws {
        // 23 bars in 4/4 at 100 BPM, with chords spanning both sides of the staff.
        var events: [TickedMIDIEvent] = []
        for eighth in 0..<(23 * 8) {
            let tick = UInt32(eighth * 240)
            let pitches: [UInt8] = [48, UInt8(60 + eighth % 4), 84]
            for note in pitches {
                events.append(.init(event: .noteOn(channel: 0, note: note, velocity: 90), absoluteTick: tick))
            }
            for note in pitches {
                events.append(.init(event: .noteOff(channel: 0, note: note), absoluteTick: tick + 240))
            }
        }
        let json = ScoreRenderer.buildJSON(events: events, bpm: 100)
        let data = try await ScorePDFExporter.pdf(json: json, title: "Ledger chords · 100 BPM")
        let document = try #require(PDFDocument(data: data))
        try #require(document.pageCount > 1)

        for index in 0..<document.pageCount {
            let page = try #require(document.page(at: index))
            let paper = page.bounds(for: .mediaBox)
            #expect(abs(paper.width - 595.28) < 0.01)
            #expect(abs(paper.height - 841.89) < 0.01)
            let ink = try inkBounds(of: page, size: paper.size)
            // Allow one raster point for antialiasing and rounding.
            #expect(ink.minX >= 35)
            #expect(ink.minY >= 35)
            #expect(ink.maxX <= paper.width - 35)
            #expect(ink.maxY <= paper.height - 35)
            if index < document.pageCount - 1 {
                #expect(abs(ink.minX - 36) <= 1)
                #expect(abs(ink.maxX - (paper.width - 36)) <= 1)
            }
        }
    }

    private func inkBounds(of page: PDFPage, size: CGSize) throws -> CGRect {
        let scale = 2.0
        let width = Int(ceil(size.width * scale))
        let height = Int(ceil(size.height * scale))
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: bitmap)
        let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            let row = pixels + y * bitmap.bytesPerRow
            for x in 0..<width where row[x] < 220 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        try #require(right >= left && bottom >= top)
        return CGRect(x: Double(left) / scale, y: Double(top) / scale,
                      width: Double(right - left + 1) / scale, height: Double(bottom - top + 1) / scale)
    }
}

struct ScoreTieTests {
    private struct Note: Decodable {
        let keys: [String]
        let duration: String
        let tieIn: Int?
        let tieOut: Int?
    }

    private struct JSONScore: Decodable {
        struct Measure: Decodable {
            let notes: [Note]
            let additionalVoices: [[Note]]?
        }
        let measures: [Measure]
    }

    @Test func matchesSingleNotesAndChordPitchesAcrossBarlines() throws {
        let json = ScoreRenderer.buildJSON(events: events([
            (60, 1680, 2160), (64, 2160, 2280),
            (67, 3600, 4080), (69, 3600, 4080),
            (72, 3960, 4200)
        ]), bpm: 120)
        let score = try decode(json)
        let measures = score.measures
        #expect(measures.count == 3)
        for (measure, pitches) in [(0, ["c/4"]), (1, ["g/4", "a/4"])] {
            let outgoing = try #require(measures[measure].notes.last)
            let incoming = try #require(measures[measure + 1].notes.first)
            #expect(outgoing.duration == "8")
            #expect(incoming.duration == "8")
            #expect(outgoing.keys == pitches)
            #expect(incoming.keys == pitches)
            #expect(outgoing.tieOut != nil)
            #expect(outgoing.tieOut == incoming.tieIn)
            #expect(outgoing.tieIn == nil && incoming.tieOut == nil)
        }
        #expect(measures[2].additionalVoices?.first?.last?.keys == ["c/5"])
        #expect(measures[2].additionalVoices?.first?.last?.tieIn == nil)
    }

    @Test func preservesMatchingTieEndpointsWhenSystemsBreakBetweenMeasures() throws {
        let json = ScoreRenderer.buildJSON(events: events([(60, 1560, 2280), (64, 1560, 2280)]), bpm: 120)
        let score = try decode(json)
        let measure = ScorePDFLayout.Measure(width: 400, above: 0, below: 0)
        let layout = ScorePDFLayout.pages(for: .init(clefWidth: 25, firstHeaderWidth: 55,
                                                     measures: [measure, measure]), height: 250)
        #expect(layout.count == 2)
        let firstSystem = try #require(layout.first?.first)
        let secondSystem = try #require(layout.last?.first)
        #expect(firstSystem.widths.count == 1 && secondSystem.widths.count == 1)
        let outgoing = try #require(score.measures[firstSystem.start].notes.last)
        let incoming = try #require(score.measures[secondSystem.start].notes.first)
        #expect(outgoing.keys == ["c/4", "e/4"])
        #expect(outgoing.keys == incoming.keys)
        #expect(outgoing.duration == "8" && incoming.duration == "8")
        #expect(outgoing.tieOut != nil && outgoing.tieOut == incoming.tieIn)
    }

    @Test func liveContinuationSurvivesWhenItsStartingMeasureScrollsOut() throws {
        let groups = [ScoreRenderer.RawChordGroup(start: 1680, maxDur: 480, notes: [60, 64])]
        let json = ScoreRenderer.buildLiveJSON(groups: groups, bpm: 120, timeSignature: MIDIFileWriter.commonTime,
                                               limit: 1)
        let score = try decode(json)
        #expect(score.measures.count == 1)
        let first = try #require(score.measures.first?.notes.first)
        #expect(first.keys == ["c/4", "e/4"])
        #expect(first.tieIn != nil && first.tieOut == nil)
    }

    private func decode(_ json: String) throws -> JSONScore {
        try JSONDecoder().decode(JSONScore.self, from: Data(json.utf8))
    }

    private func events(_ spans: [(UInt8, UInt32, UInt32)]) -> [TickedMIDIEvent] {
        spans.flatMap { note, start, end in
            [
                TickedMIDIEvent(event: .noteOn(channel: 0, note: note, velocity: 90), absoluteTick: start),
                TickedMIDIEvent(event: .noteOff(channel: 0, note: note), absoluteTick: end)
            ]
        }.sorted { $0.absoluteTick < $1.absoluteTick }
    }
}
