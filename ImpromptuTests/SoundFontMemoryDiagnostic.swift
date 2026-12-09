#if DEBUG
import AudioToolbox
import AVFoundation
import Darwin
import Foundation

/// Standalone diagnostic. See docs/reports/9-9.md for build and invocation.
@main
enum SoundFontMemoryDiagnostic {
    enum Mode: String { case reuse, recreate }
    enum DiagnosticError: Error {
        case usage, audioComponentsUnavailable, missingPreset, renderFailed, footprintUnavailable
    }

    private static let dls = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    static func main() {
        do {
            try measure()
        } catch {
            FileHandle.standardError.write(Data("SoundFont memory diagnostic: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func measure() throws {
        let args = CommandLine.arguments
        guard args.count == 3, let mode = Mode(rawValue: args[1]) else { throw DiagnosticError.usage }
        let sf2 = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
        guard sf2.lastPathComponent == "S90ES.sf2" else { throw DiagnosticError.usage }
        guard let preset = try SF2PresetParser.parse(url: sf2).min(by: {
            ($0.bank, $0.program) < ($1.bank, $1.program)
        }) else { throw DiagnosticError.missingPreset }

        guard hasComponent(type: kAudioUnitType_Output, subtype: kAudioUnitSubType_GenericOutput),
              hasComponent(type: kAudioUnitType_MusicDevice, subtype: kAudioUnitSubType_Sampler) else {
            throw DiagnosticError.audioComponentsUnavailable
        }

        let engine = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_048)!
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: buffer.frameCapacity)
        var sampler: AVAudioUnitSampler? = attachSampler(to: engine, format: format)
        try engine.start()
        defer { engine.stop() }

        print("MiB (phys_footprint), \(mode.rawValue), S90ES \(preset.bank):\(preset.program) \(preset.name)")
        try report("baseline")
        for index in 0..<12 {
            let useSF2 = index.isMultiple(of: 2)
            let url = useSF2 ? sf2 : dls
            let program = UInt8(useSF2 ? preset.program : 0)
            let lsb = useSF2 ? UInt8(preset.bank) : UInt8(kAUSampler_DefaultBankLSB)

            if mode == .recreate, index > 0 {
                engine.stop()
                if let sampler { engine.detach(sampler) }
                sampler = nil
                sampler = attachSampler(to: engine, format: format)
                try engine.start()
            }

            try autoreleasepool {
                guard let sampler else { throw DiagnosticError.renderFailed }
                try sampler.loadSoundBankInstrument(at: url, program: program, bankMSB: 0x79, bankLSB: lsb)
                try report("\(index + 1) \(url.lastPathComponent) loaded")
                sampler.startNote(60, withVelocity: 80, onChannel: 0)
                for _ in 0..<4 {
                    guard try engine.renderOffline(buffer.frameCapacity, to: buffer) == .success else {
                        throw DiagnosticError.renderFailed
                    }
                }
                sampler.stopNote(60, onChannel: 0)
            }
            Thread.sleep(forTimeInterval: 0.2)
            try report("\(index + 1) \(url.lastPathComponent) rendered")
        }

        engine.stop()
        if let sampler { engine.detach(sampler) }
        sampler = nil
        Thread.sleep(forTimeInterval: 1.5)
        try report("detached + 1.5 s")
    }

    private static func attachSampler(to engine: AVAudioEngine, format: AVAudioFormat) -> AVAudioUnitSampler {
        let sampler = AVAudioUnitSampler()
        engine.attach(sampler)
        engine.connect(sampler, to: engine.mainMixerNode, format: format)
        return sampler
    }

    private static func hasComponent(type: OSType, subtype: OSType) -> Bool {
        var description = AudioComponentDescription(componentType: type, componentSubType: subtype,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple,
                                                    componentFlags: 0, componentFlagsMask: 0)
        return AudioComponentFindNext(nil, &description) != nil
    }

    private static func report(_ label: String) throws {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw DiagnosticError.footprintUnavailable }
        print(String(format: "%.1f\t%@", Double(info.phys_footprint) / 1_048_576, label))
    }
}
#endif
