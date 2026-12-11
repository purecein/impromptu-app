import Foundation
import Testing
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
