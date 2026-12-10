import Foundation

/// Owned by the recording input lock until swapped with the main actor's spare buffer.
struct LiveScoreFeed {
    struct Event {
        let note: UInt8
        let velocity: UInt8 // Zero represents Note Off.
        let elapsedHostTime: UInt64
        let source: String

        init(note: UInt8, velocity: UInt8, elapsedHostTime: UInt64, source: String) {
            self.note = note
            self.velocity = velocity
            self.elapsedHostTime = elapsedHostTime
            self.source = source
        }

        init?(_ event: MIDIEvent, elapsedHostTime: UInt64, source: String) {
            switch event {
            case .noteOn(_, let note, let velocity):
                self.init(note: note, velocity: velocity, elapsedHostTime: elapsedHostTime, source: source)
            case .noteOff(_, let note):
                self.init(note: note, velocity: 0, elapsedHostTime: elapsedHostTime, source: source)
            default:
                return nil
            }
        }
    }

    private var storage: [Event?]
    private var next = 0
    private(set) var count = 0
    private(set) var dropped = 0

    init(capacity: Int = 2_048) {
        precondition(capacity > 0)
        storage = Array(repeating: nil, count: capacity)
    }

    mutating func append(_ event: Event) {
        storage[next] = event
        next = (next + 1) % storage.count
        if count == storage.count { dropped += 1 } else { count += 1 }
    }

    mutating func reset() {
        next = 0
        count = 0
        dropped = 0
    }

    /// Call after the swap, outside the recording input lock.
    mutating func consume() -> [Event] {
        let start = (next - count + storage.count) % storage.count
        let events = (0..<count).compactMap { offset -> Event? in
            let index = (start + offset) % storage.count
            let event = storage[index]
            storage[index] = nil
            return event
        }
        reset()
        return events
    }
}
