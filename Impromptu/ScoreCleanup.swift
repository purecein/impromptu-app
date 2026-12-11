/// Quantizes parsed MIDI notes for display and assigns each onset to one or two hands.
enum ScoreCleanup {
    enum Grid: String, CaseIterable {
        case quarter, eighth, sixteenth

        fileprivate var divisionsPerQuarter: UInt64 {
            switch self {
            case .quarter: 1
            case .eighth: 2
            case .sixteenth: 4
            }
        }
    }

    enum Hand: Int, CaseIterable {
        case right = 1
        case left = 2
    }

    struct Note: Equatable {
        let startTick: UInt64
        let duration: UInt64
        let midiNote: UInt8
        let hand: Hand
    }

    struct Result {
        let notes: [Note]
        let timeSignature: TimeSignature
        let ppqn: UInt32
    }

    static let handSpanSemitones = 15
    private static let middleC = 60.0

    /// Uses a continuous grid starting at tick zero. The meter travels with the result
    /// so the renderer can split the snapped notes at the original barlines.
    /// Returns nil when the selected grid cannot be represented in whole ticks.
    static func clean(
        notes: [ScoreRenderer.RawNote], timeSignature: TimeSignature, ppqn: UInt32, grid: Grid
    ) -> Result? {
        let quarter = UInt64(ppqn)
        guard quarter > 0, quarter.isMultiple(of: grid.divisionsPerQuarter) else { return nil }
        let step = quarter / grid.divisionsPerQuarter
        let snapped = quantize(notes, step: step)
        return Result(notes: assignHands(snapped), timeSignature: timeSignature, ppqn: ppqn)
    }

    private struct SnappedNote {
        let startTick: UInt64
        var duration: UInt64
        let midiNote: UInt8
    }

    private static func quantize(_ notes: [ScoreRenderer.RawNote], step: UInt64) -> [SnappedNote] {
        func nearestGridTick(_ tick: UInt32) -> UInt64 {
            (UInt64(tick) + step / 2) / step * step
        }

        let snapped = notes.map { note in
            SnappedNote(startTick: nearestGridTick(note.startTick),
                        duration: max(step, nearestGridTick(note.duration)), midiNote: note.midiNote)
        }.sorted { ($0.startTick, $0.midiNote) < ($1.startTick, $1.midiNote) }

        var result: [SnappedNote] = []
        result.reserveCapacity(snapped.count)
        var lastByPitch: [UInt8: Int] = [:]
        for note in snapped {
            if let previous = lastByPitch[note.midiNote] {
                let gap = note.startTick - result[previous].startTick
                if gap == 0 {
                    result[previous].duration = max(result[previous].duration, note.duration)
                    continue
                }
                result[previous].duration = min(result[previous].duration, gap)
            }
            lastByPitch[note.midiNote] = result.count
            result.append(note)
        }
        return result
    }

    private static func assignHands(_ notes: [SnappedNote]) -> [Note] {
        var result: [Note] = []
        result.reserveCapacity(notes.count)
        var leftPosition = middleC
        var rightPosition = middleC

        func assign(_ chord: ArraySlice<SnappedNote>, to hand: Hand, center: Double) {
            switch hand {
            case .left: leftPosition = center
            case .right: rightPosition = center
            }
            for note in chord {
                result.append(Note(startTick: note.startTick, duration: note.duration,
                                   midiNote: note.midiNote, hand: hand))
            }
        }

        var start = 0
        while start < notes.count {
            var end = start + 1
            while end < notes.count, notes[end].startTick == notes[start].startTick {
                end += 1
            }
            let chord = notes[start..<end]
            let span = Int(notes[end - 1].midiNote) - Int(notes[start].midiNote)
            if span > handSpanSemitones {
                var split = start + 1
                var largestGap = 0
                for index in (start + 1)..<end {
                    let gap = Int(notes[index].midiNote) - Int(notes[index - 1].midiNote)
                    if gap > largestGap {
                        split = index
                        largestGap = gap
                    }
                }
                let lower = notes[start..<split]
                let upper = notes[split..<end]
                assign(lower, to: .left, center: medianPitch(lower))
                assign(upper, to: .right, center: medianPitch(upper))
            } else {
                let center = medianPitch(chord)
                let leftDistance = abs(center - leftPosition)
                let rightDistance = abs(center - rightPosition)
                let hand: Hand
                if leftDistance == rightDistance {
                    hand = center < middleC ? .left : .right
                } else {
                    hand = leftDistance < rightDistance ? .left : .right
                }
                assign(chord, to: hand, center: center)
            }
            start = end
        }
        return result
    }

    private static func medianPitch(_ chord: ArraySlice<SnappedNote>) -> Double {
        let middle = chord.startIndex + chord.count / 2
        let lowerMiddle = middle - (chord.count.isMultiple(of: 2) ? 1 : 0)
        return (Double(chord[lowerMiddle].midiNote) + Double(chord[middle].midiNote)) / 2
    }
}
