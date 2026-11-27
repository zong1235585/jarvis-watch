import AVFAudio
import Foundation

@MainActor
final class Speaker: NSObject, Speaking, AVSpeechSynthesizerDelegate {
    private let engine: AVAudioEngine?
    private let synthesizer = AVSpeechSynthesizer()
    private var current: (utterance: AVSpeechUtterance, continuation: CheckedContinuation<Void, Never>)?

    init(engine: AVAudioEngine? = nil) {
        self.engine = engine
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, rate: Float) async {
        guard !Task.isCancelled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let voice = russianVoice() else { return }
        stop()

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        let id = ObjectIdentifier(utterance)

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                current = (utterance, continuation)
                synthesizer.usesApplicationAudioSession = engine?.isRunning ?? false
                synthesizer.speak(utterance)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if let self, self.isCurrent(id) { self.stop() }
            }
        }
    }

    func stop() {
        let continuation = current?.continuation
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
        continuation?.resume()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        notifyCompletion(of: utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        notifyCompletion(of: utterance)
    }

    private nonisolated func notifyCompletion(of utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.isCurrent(id) else { return }
            let continuation = self.current?.continuation
            self.current = nil
            continuation?.resume()
        }
    }

    private func isCurrent(_ id: ObjectIdentifier) -> Bool {
        guard let current else { return false }
        return ObjectIdentifier(current.utterance) == id
    }

    private func russianVoice() -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "ru-RU" }
        return voices.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "ru-RU")
    }
}
