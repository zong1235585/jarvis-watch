import AVFAudio
import Foundation
import WatchKit

@MainActor
final class CuePlayer: CuePlaying {
    private var engine: AVAudioEngine
    private var attachedEngine: AVAudioEngine?
    private var player = AVAudioPlayerNode()
    private var thinkingPlayer = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)
    private var current: (id: UUID, continuation: CheckedContinuation<Void, Never>)?
    private var timeout: Task<Void, Never>?
    private lazy var thinkingBuffer = format.flatMap(Self.makeThinkingBuffer)
    private var fadeOut: Task<Void, Never>?

    init(engine: AVAudioEngine, attachOnInit: Bool = true) {
        self.engine = engine
        if attachOnInit {
            attachNodes(to: engine)
        }
    }

    func reattach(to newEngine: AVAudioEngine) {
        stopImmediately()
        if let prev = attachedEngine {
            prev.detach(player)
            prev.detach(thinkingPlayer)
            attachedEngine = nil
        }
        engine = newEngine
        player = AVAudioPlayerNode()
        thinkingPlayer = AVAudioPlayerNode()
        attachNodes(to: newEngine)
    }

    private func attachNodes(to targetEngine: AVAudioEngine) {
        guard let format else { return }
        targetEngine.attach(player)
        targetEngine.connect(player, to: targetEngine.mainMixerNode, format: format)
        targetEngine.attach(thinkingPlayer)
        targetEngine.connect(thinkingPlayer, to: targetEngine.mainMixerNode, format: format)
        attachedEngine = targetEngine
    }

    func play(_ cue: SessionTone) async {
        guard !Task.isCancelled, engine.isRunning, let buffer = makeBuffer(cue) else { return }
        stop()
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                current = (id, continuation)
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: playbackCompletion(id))
                player.play()

                let duration = Double(buffer.frameLength) / buffer.format.sampleRate
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(duration + 0.5)) }
                    catch { return }
                    self?.complete(id)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.complete(id) }
        }
    }

    func startThinking() {
        guard attachedEngine === engine, engine.isRunning, let thinkingBuffer else { return }
        fadeOut?.cancel()
        fadeOut = nil
        thinkingPlayer.stop()
        thinkingPlayer.volume = 1
        thinkingPlayer.scheduleBuffer(thinkingBuffer, at: nil, options: .loops)
        thinkingPlayer.play()
    }

    func haptic(_ feedback: SessionHaptic) {
        let haptic: WKHapticType = switch feedback {
        case .start: .start
        case .stop: .stop
        case .click: .click
        case .success: .success
        case .failure: .failure
        }
        WKInterfaceDevice.current().play(haptic)
    }

    func stop() {
        if thinkingPlayer.isPlaying, fadeOut == nil {
            fadeOut = Task { [weak self] in
                guard let self else { return }
                for step in (0..<5).reversed() {
                    guard !Task.isCancelled else { return }
                    self.thinkingPlayer.volume = Float(step) / 5
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                }
                self.thinkingPlayer.stop()
                self.fadeOut = nil
            }
        }
        cancelCurrentCue()
    }

    func stopImmediately() {
        fadeOut?.cancel()
        fadeOut = nil
        thinkingPlayer.stop()
        cancelCurrentCue()
    }

    private func cancelCurrentCue() {
        guard let current else { return }
        self.current = nil
        timeout?.cancel()
        timeout = nil
        player.stop()
        current.continuation.resume()
    }

    private func complete(_ id: UUID) {
        if current?.id == id { stop() }
    }

    private nonisolated func playbackCompletion(_ id: UUID) -> AVAudioPlayerNodeCompletionHandler {
        { [weak self] _ in
            Task { @MainActor in self?.complete(id) }
        }
    }

    nonisolated static func makeThinkingBuffer(_ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = Int(format.sampleRate * 4)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        // Whole numbers of cycles over four seconds keep the sustained chord seamless.
        for index in 0..<frames {
            let phase = 2 * Double.pi * Double(index) / Double(frames)
            let swell = (1 - cos(phase)) * 0.5
            let low = 0.031 * sin(987 * phase + 0.15 * sin(phase))
            let middle = 0.019 * sin(1480 * phase + 0.23 * sin(phase * 2))
            let high = 0.008 * sin(2218 * phase) * (0.65 + 0.35 * sin(phase))
            samples[index] = Float(swell * (low + middle + high))
        }
        return buffer
    }

    private func makeBuffer(_ cue: SessionTone) -> AVAudioPCMBuffer? {
        guard let format else { return nil }
        let description = CueDescription(cue)
        let rate = format.sampleRate
        let segments = description.frequencies.map { frequency in
            (frequency, Int(rate * (frequency == 0 ? description.gap : description.duration)))
        }
        let count = segments.reduce(0) { $0 + $1.1 }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        let fade = rate * 0.012
        var offset = 0
        for (frequency, length) in segments {
            for sample in 0..<length {
                let envelope = min(1, Double(min(sample, length - sample - 1)) / fade)
                let phase = 2 * Double.pi * frequency * Double(sample) / rate
                samples[offset + sample] = Float(description.gain * envelope * sin(phase))
            }
            offset += length
        }
        return buffer
    }
}

private struct CueDescription {
    let frequencies: [Double]
    let duration: TimeInterval
    let gain: Double
    let gap: TimeInterval = 0.035

    init(_ cue: SessionTone) {
        switch cue {
        case .start:
            frequencies = [660, 0, 880]
            duration = 0.085
            gain = 0.19
        case .end:
            frequencies = [590, 0, 415]
            duration = 0.09
            gain = 0.14
        case .error:
            frequencies = [260, 0, 235]
            duration = 0.1
            gain = 0.2
        case .missed:
            frequencies = [510, 0, 280]
            duration = 0.095
            gain = 0.12
        case .quietEnd:
            frequencies = [440, 0, 335]
            duration = 0.08
            gain = 0.075
        }
    }
}
