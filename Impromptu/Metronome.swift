import AVFoundation

/// Main-queue control of the click player. Audio scheduling uses absolute host times.
final class Metronome {
    private weak var engine: AVAudioEngine?
    private let player = AVAudioPlayerNode()
    private let clicks: [MetronomeGrid.Accent: AVAudioPCMBuffer]
    private var grid: MetronomeGrid?
    private var timer: DispatchSourceTimer?
    private var nextBeat = 0
    private var lastPreview: UInt64?

    init(engine: AVAudioEngine) {
        self.engine = engine
        // The mixer converts the click source to the selected output device format.
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        clicks = Dictionary(uniqueKeysWithValues: MetronomeGrid.Accent.allCases.map {
            ($0, Self.makeClick($0, format: format))
        })
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func setGrid(_ grid: MetronomeGrid?) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard grid != self.grid else { return }
        suspend()
        self.grid = grid
        resume()
    }

    func setVolume(_ value: Double) {
        dispatchPrecondition(condition: .onQueue(.main))
        player.volume = Float(value)
    }

    func previewVolume() {
        dispatchPrecondition(condition: .onQueue(.main))
        // During a take with clicks, the already scheduled beats give live volume feedback.
        guard grid == nil, engine?.isRunning == true, let click = clicks[.downbeat] else { return }
        let now = mach_absolute_time()
        let minimumGap = AVAudioTime.hostTime(forSeconds: 0.12)
        if let lastPreview, now - lastPreview < minimumGap { return }
        lastPreview = now
        player.scheduleBuffer(click, completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        suspend()
        grid = nil
    }

    func suspend() {
        dispatchPrecondition(condition: .onQueue(.main))
        timer?.cancel()
        timer = nil
        player.stop()
        lastPreview = nil
    }

    func resume() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard grid != nil, timer == nil else { return }
        nextBeat = 0
        refill()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.refill() }
        self.timer = timer
        timer.resume()
    }

    private func refill() {
        guard let grid, engine?.isRunning == true else { return }
        let now = mach_absolute_time()
        let firstFutureBeat = grid.firstBeat(atOrAfter: now)
        let horizon = now + AVAudioTime.hostTime(forSeconds: 0.75)
        var scheduled = false

        // A trigger delivered just after its host timestamp cannot be rendered retroactively.
        // Sound that initial click at the earliest available frame; subsequent beats stay on-grid.
        if nextBeat == 0, firstFutureBeat == 1, now - grid.origin <= AVAudioTime.hostTime(forSeconds: 0.04),
           let click = clicks[.downbeat] {
            player.scheduleBuffer(click, completionHandler: nil)
            scheduled = true
        }
        nextBeat = max(nextBeat, firstFutureBeat)
        while grid.hostTime(forBeat: nextBeat) <= horizon {
            if let click = clicks[grid.accent(forBeat: nextBeat)] {
                let time = AVAudioTime(hostTime: grid.hostTime(forBeat: nextBeat))
                player.scheduleBuffer(click, at: time, options: [], completionHandler: nil)
                scheduled = true
            }
            nextBeat += 1
        }
        if scheduled, !player.isPlaying { player.play() }
    }

    static func makeClick(_ accent: MetronomeGrid.Accent, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sampleRate = format.sampleRate
        let duration = 0.032
        let attack = 0.003
        let frameCount = AVAudioFrameCount((duration * sampleRate).rounded())
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let frequency = accent == .downbeat ? 1_000.0 : 800.0
        let gain = accent == .ordinary ? 0.32 : 0.65
        // Standard mono Float32 format, connected unchanged to the player.
        let samples = buffer.floatChannelData![0]
        for frame in 0..<Int(frameCount) {
            let time = Double(frame) / sampleRate
            let envelope = time < attack ? time / attack : max(0, (duration - time) / (duration - attack))
            samples[frame] = Float(gain * envelope * sin(2 * .pi * frequency * time))
        }
        samples[Int(frameCount) - 1] = 0
        return buffer
    }

    deinit { timer?.cancel() }
}
