import Foundation

/// Serializes the file viewer's quantized score as an uncompressed MusicXML 3.1 piano part.
enum MusicXMLWriter {
    private struct Segment {
        let offset: UInt32
        let ticks: UInt32
        let pitches: [UInt8]
        let tieFromPrevious: Bool
        let tieToNext: Bool
    }

    private static let noteTypes = [
        "w": "whole", "h": "half", "q": "quarter", "8": "eighth", "16": "16th"
    ]

    static func xml(for score: ScoreRenderer.QuantizedScore, title: String) -> String {
        let meter = score.timeSignature
        let barTicks = ScoreRenderer.measureTicks(meter)
        let measures = splitAtBarlines(score.measures, barTicks: UInt64(barTicks))
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE score-partwise PUBLIC "-//Recordare//DTD MusicXML 3.1 Partwise//EN" "http://www.musicxml.org/dtds/partwise.dtd">
        <score-partwise version="3.1">
        <movement-title>\(escaped(title))</movement-title>
        <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
        <part id="P1">

        """

        for (index, voices) in measures.enumerated() {
            xml += "<measure number=\"\(index + 1)\">\n"
            if index == 0 {
                xml += """
                <attributes>
                <divisions>\(ScoreRenderer.ppqn)</divisions><key><fifths>0</fifths></key>
                <time><beats>\(meter.numerator)</beats><beat-type>\(meter.denominator)</beat-type></time>
                <staves>2</staves><part-symbol>brace</part-symbol>
                <clef number="1"><sign>G</sign><line>2</line></clef>
                <clef number="2"><sign>F</sign><line>4</line></clef>
                </attributes>
                <sound tempo="\(score.bpm)"/>

                """
            }

            // The file viewer currently assigns all pitches to the treble staff.
            appendVoice(voices[0] ?? [], voice: 1, barTicks: barTicks, to: &xml)
            for voice in voices.keys.sorted() where voice > 0 {
                xml += "<backup><duration>\(barTicks)</duration></backup>\n"
                // Voice 2 belongs to the bass staff. Extra treble voices preserve overlapping ties.
                appendVoice(voices[voice] ?? [], voice: voice + 2, barTicks: barTicks, to: &xml)
            }
            xml += "<backup><duration>\(barTicks)</duration></backup>\n"
            xml += "<note><rest measure=\"yes\"/><duration>\(barTicks)</duration><voice>2</voice><staff>2</staff></note>\n"
            xml += "</measure>\n"
        }
        xml += "</part>\n</score-partwise>\n"
        return xml
    }

    private static func splitAtBarlines(
        _ measures: [[ScoreRenderer.BeatSlot]], barTicks: UInt64
    ) -> [[Int: [Segment]]] {
        var result = Array(repeating: [Int: [Segment]](), count: max(1, measures.count))
        var voiceEnds: [UInt64] = []
        for measure in measures {
            for slot in measure {
                guard let span = slot.quantizedSpan else { continue }
                let voice = voiceEnds.firstIndex { $0 <= span.lowerBound } ?? voiceEnds.count
                if voice == voiceEnds.count {
                    voiceEnds.append(span.upperBound)
                } else {
                    voiceEnds[voice] = span.upperBound
                }

                var start = span.lowerBound
                while start < span.upperBound {
                    let measureIndex = Int(start / barTicks)
                    let offset = start % barTicks
                    let ticks = min(barTicks - offset, span.upperBound - start)
                    let end = start + ticks
                    result[measureIndex][voice, default: []].append(Segment(
                        offset: UInt32(offset), ticks: UInt32(ticks), pitches: slot.midiNotes,
                        tieFromPrevious: start > span.lowerBound, tieToNext: end < span.upperBound
                    ))
                    start = end
                }
            }
        }
        return result
    }

    private static func appendVoice(
        _ segments: [Segment], voice: Int, barTicks: UInt32, to xml: inout String
    ) {
        var cursor: UInt32 = 0
        for segment in segments {
            appendGap(segment.offset - cursor, voice: voice, to: &xml)
            appendRhythm(segment.ticks, pitches: segment.pitches, voice: voice,
                         tieFromPrevious: segment.tieFromPrevious, tieToNext: segment.tieToNext, to: &xml)
            cursor = segment.offset + segment.ticks
        }
        appendGap(barTicks - cursor, voice: voice, to: &xml)
    }

    private static func appendGap(_ ticks: UInt32, voice: Int, to xml: inout String) {
        guard ticks > 0 else { return }
        if voice == 1 {
            appendRhythm(ticks, pitches: [], voice: voice, tieFromPrevious: false, tieToNext: false, to: &xml)
        } else {
            xml += "<forward><duration>\(ticks)</duration><voice>\(voice)</voice><staff>1</staff></forward>\n"
        }
    }

    private static func appendRhythm(
        _ ticks: UInt32, pitches: [UInt8], voice: Int,
        tieFromPrevious: Bool, tieToNext: Bool, to xml: inout String
    ) {
        var remaining = ticks
        while remaining > 0 {
            let duration = ScoreRenderer.duration(atMost: remaining)
            // Imported meters can leave a remainder smaller than the viewer's duration grid.
            let length = duration?.ticks ?? remaining
            let type = duration.flatMap { noteTypes[$0.base] }
            var notation = type.map { "<type>\($0)</type>" } ?? ""
            if duration?.dots == 1 { notation += "<dot/>" }
            let rhythm = "<duration>\(length)</duration>"
            let voiceElement = "<voice>\(voice)</voice>"
            let staff = "<staff>1</staff>"

            if pitches.isEmpty {
                xml += "<note><rest/>\(rhythm)\(voiceElement)\(notation)\(staff)</note>\n"
            } else {
                let stops = tieFromPrevious || remaining < ticks
                let starts = tieToNext || length < remaining
                let ties = tieElements("tie", stops: stops, starts: starts)
                let tied = tieElements("tied", stops: stops, starts: starts)
                let notations = tied.isEmpty ? "" : "<notations>\(tied)</notations>"
                for (index, midi) in pitches.enumerated() {
                    let pitch = ScoreRenderer.pitch(midi)
                    let chord = index == 0 ? "" : "<chord/>"
                    // MusicXML octaves start at 0. Encode MIDI 0...11 with a chromatic
                    // alteration so their sounding pitches remain below written octave 0.
                    let octave = max(0, pitch.octave)
                    let alteration = (pitch.acc == nil ? 0 : 1) + 12 * (pitch.octave - octave)
                    let alter = alteration == 0 ? "" : "<alter>\(alteration)</alter>"
                    let accidental = alteration == 1 && !stops ? "<accidental>sharp</accidental>" : ""
                    let pitched = "<pitch><step>\(pitch.step.uppercased())</step>\(alter)<octave>\(octave)</octave></pitch>"
                    xml += "<note>\(chord)\(pitched)\(rhythm)\(ties)\(voiceElement)\(notation)\(accidental)\(staff)\(notations)</note>\n"
                }
            }
            remaining -= length
        }
    }

    private static func tieElements(_ element: String, stops: Bool, starts: Bool) -> String {
        let stop = stops ? "<\(element) type=\"stop\"/>" : ""
        let start = starts ? "<\(element) type=\"start\"/>" : ""
        return stop + start
    }

    private static func escaped(_ text: String) -> String {
        let valid = text.unicodeScalars.filter {
            switch $0.value {
            case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: true
            default: false
            }
        }
        return String(String.UnicodeScalarView(valid))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
