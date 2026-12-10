import Foundation
import CoreMIDI
import Combine

final class MIDIManager: ObservableObject {
    @Published private(set) var connectedSources: [String] = []   // 표시용 전체 이름
    @Published private(set) var lastEventDescription: String = "—"

    private let sourceCatalog = CurrentValueSubject<[MIDIInputSource], Never>([])
    var sourceUpdates: AnyPublisher<[MIDIInputSource], Never> { sourceCatalog.eraseToAnyPublisher() }

    typealias EventDelivery = (MIDIEvent, UInt64) -> Void
    typealias PacketEvents = (EventDelivery) -> Void

    private var midiClient  = MIDIClientRef()
    private var inputPort   = MIDIPortRef()
    private var connectedEndpoints: Set<MIDIEndpointRef> = []
    private let readSources: @MainActor () -> [MIDIInputSource]

    init(readSources: @escaping @MainActor () -> [MIDIInputSource] = { MIDIInputSource.current() }) {
        self.readSources = readSources
    }

    @MainActor
    func startReceiving(onPacket: @escaping (MIDIEndpointRef, PacketEvents) -> Void) {
        guard midiClient == 0, inputPort == 0 else { return }
        setupClient()
        setupInputPort(onPacket: onPacket)
        refresh()
    }

    // MARK: - Setup

    private func setupClient() {
        MIDIClientCreateWithBlock(
            "net.ceinfactory.app.impromptu.client" as CFString,
            &midiClient
        ) { [weak self] notificationPtr in
            self?.handleNotification(notificationPtr)
        }
    }

    func handleNotification(_ notification: UnsafePointer<MIDINotification>) {
        MIDIInputSource.scheduleCatalogRefresh(for: notification) { [weak self] in self?.refresh() }
    }

    private func setupInputPort(onPacket: @escaping (MIDIEndpointRef, PacketEvents) -> Void) {
        MIDIInputPortCreateWithBlock(
            midiClient,
            "net.ceinfactory.app.impromptu.input" as CFString,
            &inputPort
        ) { [weak self] packetListPtr, srcConnRef in
            guard let self, let srcConnRef else { return }
            let endpoint = MIDIEndpointRef(UInt(bitPattern: srcConnRef))
            onPacket(endpoint) { deliver in
                self.handlePacketList(packetListPtr, deliver: deliver)
            }
        }
    }

    // MARK: - Source management

    @MainActor
    private func refresh() {
        let sources = readSources()
        let currentEndpoints = Set(sources.map(\.id))
        for ep in connectedEndpoints.subtracting(currentEndpoints) {
            MIDIPortDisconnectSource(inputPort, ep)
            connectedEndpoints.remove(ep)
        }

        // Install the resolved routing before CoreMIDI can deliver from newly connected endpoints.
        if sourceCatalog.value != sources { sourceCatalog.send(sources) }
        let displayNames = sources.map(\.displayName)
        if connectedSources != displayNames { connectedSources = displayNames }

        guard inputPort != 0 else { return }
        for ep in currentEndpoints.subtracting(connectedEndpoints) {
            let status = MIDIPortConnectSource(inputPort, ep, UnsafeMutableRawPointer(bitPattern: UInt(ep)))
            if status == noErr { connectedEndpoints.insert(ep) }
        }
    }

    // MARK: - Packet handling

    private func handlePacketList(_ listPtr: UnsafePointer<MIDIPacketList>, deliver: EventDelivery) {
        let packetOffset = MemoryLayout<MIDIPacketList>.offset(of: \.packet)!
        var packet = UnsafeRawPointer(listPtr).advanced(by: packetOffset).assumingMemoryBound(to: MIDIPacket.self)
        for _ in 0..<listPtr.pointee.numPackets {
            parsePacket(packet, deliver: deliver)
            packet = UnsafePointer(MIDIPacketNext(packet))
        }
    }

    private func parsePacket(_ packet: UnsafePointer<MIDIPacket>, deliver: EventDelivery) {
        let hostTime = packet.pointee.timeStamp
        let length = Int(packet.pointee.length)
        let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \.data)!
        let data = UnsafeRawPointer(packet).advanced(by: dataOffset)
        let buf = UnsafeRawBufferPointer(start: data, count: length)
        var i = 0
        while i < length {
            let status = buf[i]

            // 실시간 메시지 (0xF8–0xFF) — 건너뜀
            if status >= 0xF8 { i += 1; continue }

            // SysEx
            if status == 0xF0 {
                i += 1
                while i < length && buf[i] != 0xF7 { i += 1 }
                i += 1
                continue
            }

            guard status >= 0x80 else { i += 1; continue }

            let type = status & 0xF0
            let ch   = status & 0x0F
            let rem  = length - i

            switch type {
            case 0x80 where rem >= 3:
                emit(.noteOff(channel: ch, note: buf[i + 1]),
                     hostTime: hostTime, deliver: deliver)
                i += 3

            case 0x90 where rem >= 3:
                let note = buf[i + 1], vel = buf[i + 2]
                emit(vel == 0
                     ? .noteOff(channel: ch, note: note)
                     : .noteOn(channel: ch, note: note, velocity: vel),
                     hostTime: hostTime, deliver: deliver)
                i += 3

            case 0xA0 where rem >= 3:   // Poly aftertouch — 무시
                i += 3

            case 0xB0 where rem >= 3:
                emit(.controlChange(channel: ch,
                                    controller: buf[i + 1],
                                    value: buf[i + 2]),
                     hostTime: hostTime, deliver: deliver)
                i += 3

            case 0xC0 where rem >= 2:   // Program change — 무시
                i += 2

            case 0xD0 where rem >= 2:
                emit(.aftertouch(channel: ch, pressure: buf[i + 1]),
                     hostTime: hostTime, deliver: deliver)
                i += 2

            case 0xE0 where rem >= 3:
                let value = (UInt16(buf[i + 2]) << 7) | UInt16(buf[i + 1])
                emit(.pitchBend(channel: ch, value: value),
                     hostTime: hostTime, deliver: deliver)
                i += 3

            default:
                i += 1
            }
        }
    }

    private func emit(_ event: MIDIEvent, hostTime: UInt64, deliver: EventDelivery) {
        deliver(event, hostTime)
        let desc = event.debugDescription
        DispatchQueue.main.async { [weak self] in
            self?.lastEventDescription = desc
        }
    }

    // MARK: - Name normalization

    /// 레거시 설정 조회용. "KOMPLETE KONTROL S61" → "S61"
    static func normalizedName(_ displayName: String) -> String {
        displayName.split(separator: " ").last.map(String.init) ?? displayName
    }

    // MARK: - Cleanup

    deinit {
        if inputPort  != 0 { MIDIPortDispose(inputPort) }
        if midiClient != 0 { MIDIClientDispose(midiClient) }
    }
}
