import AVFoundation

/// Main-queue control of the click player. Audio scheduling uses absolute host times.
final class Metronome {
    private struct ScheduledClick {
        let player = AVAudioPlayerNode()
        var hostTime: UInt64?
        var accent: MetronomeGrid.Accent?
    }

    private static let lookahead = 0.75
    private static let clickDuration = 0.032
    // At 240 BPM in x/16, the shortest interval is 62.5 ms.
    // Cover the full lookahead and the click that may already be playing.
    private static let slotCount = Int(ceil((lookahead + clickDuration) / 0.0625)) + 1

    private weak var engine: AVAudioEngine?
    private let preview = AVAudioPlayerNode()
    private var scheduledClicks = (0..<slotCount).map { _ in ScheduledClick() }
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
        for player in scheduledClicks.map(\.player) + [preview] {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
    }

    func setGrid(_ grid: MetronomeGrid?) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard grid != self.grid else { return }
        if let grid, Self.replaceClicks(restoring: grid, from: self.grid,
                                        scheduled: scheduledClicks.map { ($0.hostTime, $0.accent) },
                                        now: mach_absolute_time, cancel: clearClick) {
            self.grid = grid
            nextBeat = grid.firstBeat(atOrAfter: mach_absolute_time())
            refill()
        } else if let grid, grid.isRetimed, self.grid != nil {
            self.grid = grid
            replacePendingClicks(from: grid.origin)
            nextBeat = 0
            refill()
        } else {
            suspend()
            self.grid = grid
            resume()
        }
    }

    static func replaceClicks(
        restoring grid: MetronomeGrid, from previous: MetronomeGrid?,
        scheduled: [(hostTime: UInt64?, accent: MetronomeGrid.Accent?)],
        now: () -> UInt64, cancel: (Int) -> Void
    ) -> Bool {
        guard let previous, previous.isRetimed, grid.origin < previous.origin else { return false }
        for (index, click) in scheduled.enumerated() {
            guard let time = click.hostTime, time >= previous.origin else { continue }
            let beat = grid.firstBeat(atOrAfter: time)
            if grid.hostTime(forBeat: beat) == time, grid.accent(forBeat: beat) == click.accent { continue }
            if time > now() { cancel(index) }
        }
        return true
    }

    private func replacePendingClicks(from origin: UInt64) {
        // Each queued click has its own player so cancellation leaves an audible click intact.
        for index in scheduledClicks.indices {
            guard let time = scheduledClicks[index].hostTime, time >= origin,
                  time >= mach_absolute_time() else { continue }
            // Repeated turns before the boundary can reuse the downbeat already queued there.
            if time == origin, scheduledClicks[index].accent == .downbeat { continue }
            clearClick(at: index)
        }
    }

    func setVolume(_ value: Double) {
        dispatchPrecondition(condition: .onQueue(.main))
        preview.volume = Float(value)
        for click in scheduledClicks { click.player.volume = Float(value) }
    }

    func previewVolume() {
        dispatchPrecondition(condition: .onQueue(.main))
        // During a take with clicks, the already scheduled beats give live volume feedback.
        guard grid == nil, engine?.isRunning == true, let click = clicks[.downbeat] else { return }
        let now = mach_absolute_time()
        let minimumGap = AVAudioTime.hostTime(forSeconds: 0.12)
        if let lastPreview, now - lastPreview < minimumGap { return }
        lastPreview = now
        preview.scheduleBuffer(click, completionHandler: nil)
        if !preview.isPlaying { preview.play() }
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
        preview.stop()
        for index in scheduledClicks.indices where scheduledClicks[index].hostTime != nil {
            clearClick(at: index)
        }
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
        let horizon = now + AVAudioTime.hostTime(forSeconds: Self.lookahead)

        // The Phase 7 start tolerance applies to a trigger, never to a retimed boundary.
        if !grid.isRetimed, nextBeat == 0, firstFutureBeat == 1,
           now - grid.origin <= AVAudioTime.hostTime(forSeconds: 0.04) {
            _ = schedule(.downbeat, at: now, now: now, immediately: true)
        }
        nextBeat = max(nextBeat, firstFutureBeat)
        while grid.hostTime(forBeat: nextBeat) <= horizon {
            let time = grid.hostTime(forBeat: nextBeat)
            guard schedule(grid.accent(forBeat: nextBeat), at: time, now: now) else { return }
            nextBeat += 1
        }
    }

    private func schedule(_ accent: MetronomeGrid.Accent, at time: UInt64, now: UInt64,
                          immediately: Bool = false) -> Bool {
        if scheduledClicks.contains(where: { $0.hostTime == time }) { return true }
        let duration = AVAudioTime.hostTime(forSeconds: Self.clickDuration)
        guard let index = scheduledClicks.firstIndex(where: {
            guard let start = $0.hostTime else { return true }
            return start + duration <= now
        }), let click = clicks[accent] else { return false }

        clearClick(at: index)
        let player = scheduledClicks[index].player
        scheduledClicks[index].hostTime = time
        scheduledClicks[index].accent = accent
        let audioTime = immediately ? nil : AVAudioTime(hostTime: time)
        player.scheduleBuffer(click, at: audioTime, options: [], completionHandler: nil)
        player.play()
        return true
    }

    private func clearClick(at index: Int) {
        scheduledClicks[index].player.stop()
        scheduledClicks[index].hostTime = nil
        scheduledClicks[index].accent = nil
    }

    static func makeClick(_ accent: MetronomeGrid.Accent, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sampleRate = format.sampleRate
        let duration = clickDuration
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
