import CoreMIDI
import Foundation
import Observation
import os

struct MIDIInputSource: Identifiable, Equatable {
    let id: MIDIEndpointRef
    let displayName: String

    static func current() -> [Self] {
        (0..<MIDIGetNumberOfSources()).compactMap { index in
            let endpoint = MIDIGetSource(index)
            guard endpoint != 0 else { return nil }

            var name: Unmanaged<CFString>?
            let status = MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name)
            let displayName = (status == noErr ? name?.takeRetainedValue() as String? : nil) ?? "Unknown"
            return Self(id: endpoint, displayName: displayName)
        }
    }

    static func scheduleCatalogRefresh(
        for notification: UnsafePointer<MIDINotification>,
        refresh: @escaping @MainActor @Sendable () -> Void
    ) {
        switch notification.pointee.messageID {
        case .msgObjectAdded, .msgObjectRemoved, .msgSetupChanged:
            break
        case .msgPropertyChanged:
            guard notification.pointee.messageSize >= MemoryLayout<MIDIObjectPropertyChangeNotification>.size else {
                return
            }
            let change = UnsafeRawPointer(notification).assumingMemoryBound(to: MIDIObjectPropertyChangeNotification.self)
            // A device or entity name can change a child endpoint's display name.
            let property = change.pointee.propertyName.takeUnretainedValue()
            guard property == kMIDIPropertyName || property == kMIDIPropertyDisplayName else { return }
        default:
            return
        }
        DispatchQueue.main.async { refresh() }
    }
}

@MainActor
protocol PortActivityInput: AnyObject {
    func open(
        onActivity: @escaping @Sendable (MIDIEndpointRef, ContinuousClock.Instant) -> Void,
        onSourcesChanged: @escaping @MainActor @Sendable () -> Void
    ) -> Bool
    func sources() -> [MIDIInputSource]
    func connect(_ endpoint: MIDIEndpointRef) -> Bool
    func disconnect(_ endpoint: MIDIEndpointRef)
    func close()
}

@MainActor
@Observable
final class PortActivityMonitor {
    private(set) var sources: [MIDIInputSource] = []
    private(set) var activeEndpoints: Set<MIDIEndpointRef> = []

    @ObservationIgnored private let input: any PortActivityInput
    @ObservationIgnored private var connectedEndpoints: Set<MIDIEndpointRef> = []
    @ObservationIgnored private var timestamps: ActivityTimestamps?

    init(input: any PortActivityInput) {
        self.input = input
    }

    convenience init() {
        self.init(input: CoreMIDIPortActivityInput())
    }

    func start() {
        guard timestamps == nil else { return }

        let timestamps = ActivityTimestamps()
        self.timestamps = timestamps
        let opened = input.open(onActivity: { endpoint, instant in
            timestamps.record(endpoint, at: instant)
        }, onSourcesChanged: { [weak self, weak timestamps] in
            guard let self, let timestamps, self.timestamps === timestamps else { return }
            self.refreshSources()
        })
        if opened {
            refreshSources()
        } else {
            self.timestamps = nil
            sources = input.sources()
        }
    }

    func stop() {
        timestamps = nil
        for endpoint in connectedEndpoints {
            input.disconnect(endpoint)
        }
        input.close()
        connectedEndpoints.removeAll()
        activeEndpoints.removeAll()
    }

    private func refreshSources() {
        guard let timestamps else { return }
        let currentSources = input.sources()
        let currentEndpoints = Set(currentSources.map(\.id))

        for endpoint in connectedEndpoints.subtracting(currentEndpoints) {
            timestamps.remove(endpoint)
            input.disconnect(endpoint)
            connectedEndpoints.remove(endpoint)
        }
        for endpoint in currentEndpoints.subtracting(connectedEndpoints) {
            timestamps.add(endpoint)
            if input.connect(endpoint) {
                connectedEndpoints.insert(endpoint)
            } else {
                timestamps.remove(endpoint)
            }
        }

        if sources != currentSources { sources = currentSources }
        if !activeEndpoints.isSubset(of: connectedEndpoints) {
            activeEndpoints.formIntersection(connectedEndpoints)
        }
    }

    func sample(at now: ContinuousClock.Instant = ContinuousClock.now) {
        let active = timestamps?.activeEndpoints(since: now - .milliseconds(200)) ?? []
        if activeEndpoints != active { activeEndpoints = active }
    }
}

private final class ActivityTimestamps: Sendable {
    private struct Entry {
        var lastReceived: ContinuousClock.Instant?
    }

    private let entries = OSAllocatedUnfairLock(initialState: [MIDIEndpointRef: Entry]())

    func add(_ endpoint: MIDIEndpointRef) {
        entries.withLock { $0[endpoint] = Entry() }
    }

    func remove(_ endpoint: MIDIEndpointRef) {
        entries.withLock { _ = $0.removeValue(forKey: endpoint) }
    }

    func record(_ endpoint: MIDIEndpointRef, at instant: ContinuousClock.Instant) {
        entries.withLock {
            guard let entry = $0[endpoint] else { return }
            $0[endpoint]?.lastReceived = max(entry.lastReceived ?? instant, instant)
        }
    }

    func activeEndpoints(since cutoff: ContinuousClock.Instant) -> Set<MIDIEndpointRef> {
        entries.withLock { entries in
            entries.reduce(into: []) { active, entry in
                if let lastReceived = entry.value.lastReceived, lastReceived > cutoff {
                    active.insert(entry.key)
                }
            }
        }
    }
}

private final class CoreMIDIPortActivityInput: PortActivityInput {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()

    func open(
        onActivity: @escaping @Sendable (MIDIEndpointRef, ContinuousClock.Instant) -> Void,
        onSourcesChanged: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        let clientStatus = MIDIClientCreateWithBlock(
            "net.ceinfactory.app.impromptu.monitor.client" as CFString, &client
        ) { @Sendable notification in
            MIDIInputSource.scheduleCatalogRefresh(for: notification, refresh: onSourcesChanged)
        }
        guard clientStatus == noErr else { return false }

        let portStatus = MIDIInputPortCreateWithBlock(
            client, "net.ceinfactory.app.impromptu.monitor.input" as CFString, &port
        ) { @Sendable list, source in
            guard let source, Self.containsActivity(in: list) else { return }
            onActivity(MIDIEndpointRef(UInt(bitPattern: source)), ContinuousClock.now)
        }
        if portStatus != noErr { close() }
        return portStatus == noErr
    }

    func sources() -> [MIDIInputSource] { MIDIInputSource.current() }

    func connect(_ endpoint: MIDIEndpointRef) -> Bool {
        MIDIPortConnectSource(port, endpoint, UnsafeMutableRawPointer(bitPattern: UInt(endpoint))) == noErr
    }

    func disconnect(_ endpoint: MIDIEndpointRef) {
        MIDIPortDisconnectSource(port, endpoint)
    }

    func close() {
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
        port = 0
        client = 0
    }

    deinit {
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
    }

    private nonisolated static func containsActivity(in list: UnsafePointer<MIDIPacketList>) -> Bool {
        // Walk the original variable-length packets. A copied packet holds only 256 data bytes.
        let packetOffset = MemoryLayout<MIDIPacketList>.offset(of: \.packet)!
        let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \.data)!
        var packet = UnsafeRawPointer(list).advanced(by: packetOffset).assumingMemoryBound(to: MIDIPacket.self)
        for _ in 0..<list.pointee.numPackets {
            let data = UnsafeRawPointer(packet).advanced(by: dataOffset)
            let bytes = UnsafeRawBufferPointer(start: data, count: Int(packet.pointee.length))
            if MIDIChannelActivity.count(in: bytes) > 0 { return true }
            packet = UnsafePointer(MIDIPacketNext(packet))
        }
        return false
    }
}

enum MIDIChannelActivity {
    /// CoreMIDI packet boundaries preserve complete channel messages. Running status
    /// and interleaved real-time bytes are also accepted within a byte sequence.
    static func count(in bytes: some Sequence<UInt8>) -> Int {
        var count = 0
        var messageLength = 0
        var remaining = 0
        var inSysEx = false

        for byte in bytes {
            if byte >= 0xF8 { continue }
            if inSysEx {
                if byte == 0xF7 { inSysEx = false }
                continue
            }

            switch byte {
            case 0x80...0xEF:
                let type = byte & 0xF0
                messageLength = type == 0xC0 || type == 0xD0 ? 1 : 2
                remaining = messageLength
            case 0xF0...0xF7:
                inSysEx = byte == 0xF0
                messageLength = 0
                remaining = 0
            default:
                guard messageLength > 0 else { continue }
                if remaining == 0 { remaining = messageLength }
                remaining -= 1
                if remaining == 0 { count += 1 }
            }
        }

        return count
    }
}
