import Combine
import CoreMIDI
import Foundation
import Testing
@testable import Impromptu

struct PortActivityMonitorTests {
    @Test func recognizesEveryChannelMessageType() {
        let messages: [[UInt8]] = [
            [0x90, 60, 100], [0x80, 60, 0], [0xB0, 1, 20], [0xE0, 0, 64],
            [0xD0, 90], [0xA0, 60, 90], [0xC0, 4]
        ]
        for message in messages {
            #expect(MIDIChannelActivity.count(in: message) == 1)
        }
        #expect(MIDIChannelActivity.count(in: [0x9F, 60, 0]) == 1)
        #expect(MIDIChannelActivity.count(in: [0x90, 60]) == 0)
    }

    @Test func ignoresSystemMessagesAndClearsRunningStatusForSystemCommon() {
        for status in UInt8(0xF8)...0xFF {
            #expect(MIDIChannelActivity.count(in: [status]) == 0)
        }
        let systemMessages: [[UInt8]] = [
            [0xF0, 0x7D, 0xF8, 1, 2, 0xF7],
            [0xF1, 2], [0xF2, 1, 2], [0xF3, 1], [0xF4], [0xF5], [0xF6], [0xF7]
        ]
        for message in systemMessages {
            #expect(MIDIChannelActivity.count(in: message) == 0)
            #expect(MIDIChannelActivity.count(in: [0x90, 60, 100] + message + [61, 100]) == 1)
        }
    }

    @Test func recognizesRunningStatusWithInterleavedRealtimeBytes() {
        #expect(MIDIChannelActivity.count(in: [0x90, 60, 0xF8, 100, 61, 100, 62, 0xFE, 100]) == 3)
        #expect(MIDIChannelActivity.count(in: [0xC2, 4, 0xFA, 5, 6]) == 3)
        #expect(MIDIChannelActivity.count(in: [0xB0, 1, 20, 2]) == 1)
    }

    @Test @MainActor func enteringAndLeavingConnectsAndDisconnectsEveryEndpoint() {
        let input = FakePortActivityInput()
        let monitor = PortActivityMonitor(input: input)
        #expect(input.connections.isEmpty)

        monitor.start()
        monitor.start()
        #expect(monitor.sources == input.availableSources)
        #expect(input.openCount == 1)
        #expect(input.connections == [1, 2])

        monitor.stop()
        #expect(input.connections.isEmpty)
        #expect(input.disconnections == [1, 2])
        #expect(input.closeCount == 1)
        #expect(monitor.activeEndpoints.isEmpty)
    }

    @Test @MainActor func hotPlugReconcilesConnectionsAndClearsRemovedActivity() throws {
        let input = FakePortActivityInput()
        let monitor = PortActivityMonitor(input: input)
        monitor.start()

        let now = ContinuousClock.now
        let receive = try #require(input.onActivity)
        receive(1, now)
        monitor.sample(at: now)
        #expect(monitor.activeEndpoints == [1])

        input.availableSources.removeFirst()
        input.availableSources.append(.init(id: 3, displayName: "New port"))
        input.onSourcesChanged?()
        #expect(monitor.sources.map(\.id) == [2, 3])
        #expect(input.connections == [2, 3])
        #expect(input.disconnections == [1])
        #expect(monitor.activeEndpoints.isEmpty)

        receive(1, now)
        monitor.sample(at: now)
        #expect(monitor.activeEndpoints.isEmpty)
        monitor.stop()
    }

    @Test @MainActor func propertyChangeRefreshesRecordingAndActivityCatalogs() async throws {
        let input = FakePortActivityInput()
        let monitor = PortActivityMonitor(input: input)
        let manager = MIDIManager(readSources: input.sources)
        var recordingSources: [MIDIInputSource] = []
        let subscription = manager.sourceUpdates.sink { recordingSources = $0 }
        defer {
            subscription.cancel()
            monitor.stop()
        }
        monitor.start()
        let refreshMonitor = try #require(input.onSourcesChanged)

        for (property, object, type, name): (CFString, MIDIObjectRef, MIDIObjectType, String) in [
            (kMIDIPropertyName, 100, .device, "Renamed device MIDI Port"),
            (kMIDIPropertyDisplayName, 1, .source, "Renamed endpoint")
        ] {
            input.availableSources[0] = .init(id: 1, displayName: name)
            var notification = MIDIObjectPropertyChangeNotification(
                messageID: .msgPropertyChanged,
                messageSize: UInt32(MemoryLayout<MIDIObjectPropertyChangeNotification>.size),
                object: object, objectType: type, propertyName: .passUnretained(property))
            withUnsafePointer(to: &notification) { pointer in
                let header = UnsafeRawPointer(pointer).assumingMemoryBound(to: MIDINotification.self)
                manager.handleNotification(header)
                MIDIInputSource.scheduleCatalogRefresh(for: header, refresh: refreshMonitor)
            }
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }

            #expect(recordingSources == input.availableSources)
            #expect(manager.connectedSources == input.availableSources.map(\.displayName))
            #expect(monitor.sources == input.availableSources)
            #expect(input.connections == [1, 2])
            #expect(input.disconnections.isEmpty)
        }
    }

    @Test @MainActor func matchingNormalizedNamesHaveIndependent200msWindows() throws {
        let input = FakePortActivityInput()
        let monitor = PortActivityMonitor(input: input)
        monitor.start()
        let normalizedNames = Set(monitor.sources.map { MIDIManager.normalizedName($0.displayName) })
        #expect(normalizedNames.count == 1)

        let start = ContinuousClock.now
        let receive = try #require(input.onActivity)
        receive(1, start)
        monitor.sample(at: start)
        #expect(monitor.activeEndpoints == [1])

        receive(2, start + .milliseconds(100))
        monitor.sample(at: start + .milliseconds(199))
        #expect(monitor.activeEndpoints == [1, 2])
        monitor.sample(at: start + .milliseconds(200))
        #expect(monitor.activeEndpoints == [2])

        receive(2, start + .milliseconds(290))
        receive(2, start + .milliseconds(285))
        monitor.sample(at: start + .milliseconds(489))
        #expect(monitor.activeEndpoints == [2])
        monitor.sample(at: start + .milliseconds(490))
        #expect(monitor.activeEndpoints.isEmpty)

        monitor.stop()
        monitor.start()
        receive(1, start + .milliseconds(490))
        monitor.sample(at: start + .milliseconds(490))
        #expect(monitor.activeEndpoints.isEmpty)
        monitor.stop()
    }
}

@MainActor
private final class FakePortActivityInput: PortActivityInput {
    var availableSources: [MIDIInputSource] = [
        .init(id: 1, displayName: "MPK MIDI Port"),
        .init(id: 2, displayName: "MPK DAW Port")
    ]
    private(set) var openCount = 0
    private(set) var closeCount = 0
    private(set) var connections: Set<MIDIEndpointRef> = []
    private(set) var disconnections: Set<MIDIEndpointRef> = []
    private(set) var onActivity: (@Sendable (MIDIEndpointRef, ContinuousClock.Instant) -> Void)?
    private(set) var onSourcesChanged: (@MainActor @Sendable () -> Void)?

    func open(
        onActivity: @escaping @Sendable (MIDIEndpointRef, ContinuousClock.Instant) -> Void,
        onSourcesChanged: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        openCount += 1
        self.onActivity = onActivity
        self.onSourcesChanged = onSourcesChanged
        return true
    }

    func sources() -> [MIDIInputSource] { availableSources }

    func connect(_ endpoint: MIDIEndpointRef) -> Bool {
        connections.insert(endpoint).inserted
    }

    func disconnect(_ endpoint: MIDIEndpointRef) {
        disconnections.insert(endpoint)
        connections.remove(endpoint)
    }

    func close() {
        closeCount += 1
        onActivity = nil
        onSourcesChanged = nil
    }
}
