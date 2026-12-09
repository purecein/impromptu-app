import Foundation

/// One host-clock origin for both audio scheduling and the SMF bar origin.
struct MetronomeGrid: Equatable, Sendable {
    enum Accent: CaseIterable {
        case downbeat, ordinary, secondary
    }

    let origin: UInt64
    let beatInterval: TimeInterval
    private let meter: TimeSignature

    static let hostTicksPerSecond: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer)
    }()

    init?(template: Template, origin: UInt64) {
        let meter = template.timeSignature
        let bpm = template.tempo.bpm
        guard template.metronomeEnabled, !template.tempo.isFreeTempo,
              (40...240).contains(bpm), (1...32).contains(meter.numerator),
              [2, 4, 8, 16].contains(meter.denominator) else { return nil }
        self.origin = origin
        self.meter = meter
        beatInterval = (60 / Double(bpm)) * (4 / Double(meter.denominator))
    }

    func accent(forBeat index: Int) -> Accent {
        let beatInBar = index % meter.numerator
        if beatInBar == 0 { return .downbeat }
        if meter.denominator == 8, meter.numerator.isMultiple(of: 3), beatInBar.isMultiple(of: 3) {
            return .secondary
        }
        return .ordinary
    }

    func hostTime(forBeat index: Int) -> UInt64 {
        origin + UInt64((Double(index) * beatInterval * Self.hostTicksPerSecond).rounded())
    }

    /// The absolute tick of a boundary is rounded once to a representable host time.
    private func beat(atOrBefore time: UInt64) -> Int {
        guard time > origin else { return 0 }
        let estimate = Int(Double(time - origin) / (beatInterval * Self.hostTicksPerSecond))
        if hostTime(forBeat: estimate + 1) <= time { return estimate + 1 }
        if hostTime(forBeat: estimate) > time { return estimate - 1 }
        return estimate
    }

    func firstBeat(atOrAfter time: UInt64) -> Int {
        let previous = beat(atOrBefore: time)
        return hostTime(forBeat: previous) < time ? previous + 1 : previous
    }

    func barStart(containing time: UInt64) -> UInt64 {
        let beatIndex = beat(atOrBefore: time)
        return hostTime(forBeat: beatIndex - beatIndex % meter.numerator)
    }
}
