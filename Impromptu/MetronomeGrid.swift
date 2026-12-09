import Foundation

/// One host-clock origin for both audio scheduling and the SMF bar origin.
struct MetronomeGrid: Equatable, Sendable {
    enum Accent: CaseIterable {
        case downbeat, ordinary, secondary
    }

    let origin: UInt64
    let beatInterval: TimeInterval
    let isRetimed: Bool
    private let meter: TimeSignature

    static let hostTicksPerSecond: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer)
    }()

    init?(template: Template, origin: UInt64, bpm: Int? = nil) {
        let meter = template.timeSignature
        let bpm = bpm ?? template.tempo.bpm
        guard template.metronomeEnabled, !template.tempo.isFreeTempo,
              (40...240).contains(bpm), (1...32).contains(meter.numerator),
              [2, 4, 8, 16].contains(meter.denominator) else { return nil }
        self.init(origin: origin, meter: meter, bpm: bpm)
    }

    private init(origin: UInt64, meter: TimeSignature, bpm: Int, isRetimed: Bool = false) {
        self.origin = origin
        self.meter = meter
        self.isRetimed = isRetimed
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

    /// The next old click becomes the first downbeat of the new tempo.
    /// Further edits before that click retain the same pending boundary.
    func retimed(to bpm: Int, meter: TimeSignature? = nil, at time: UInt64) -> Self {
        let next = firstBeat(atOrAfter: time)
        let boundary = hostTime(forBeat: next) > time ? next : next + 1
        return Self(origin: hostTime(forBeat: boundary), meter: meter ?? self.meter, bpm: bpm, isRetimed: true)
    }

    func hasSameTiming(as other: Self) -> Bool {
        meter == other.meter && beatInterval == other.beatInterval
    }

    static func fileOrigin(forFirstNote time: UInt64, grids: [Self]) -> UInt64 {
        let grid = grids.last(where: { $0.origin <= time }) ?? grids.first
        return grid?.barStart(containing: time) ?? time
    }

    func barStart(containing time: UInt64) -> UInt64 {
        let beatIndex = beat(atOrBefore: time)
        return hostTime(forBeat: beatIndex - beatIndex % meter.numerator)
    }
}
