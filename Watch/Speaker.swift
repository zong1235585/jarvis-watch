import AVFAudio
import Foundation

@MainActor
final class Speaker: NSObject, Speaking, AVSpeechSynthesizerDelegate {
    private let engine: AVAudioEngine?
    private let api: any VoiceAPIClient
    private let synthesizer = AVSpeechSynthesizer()
    private var current: (utterance: AVSpeechUtterance, continuation: CheckedContinuation<Void, Never>)?
    private var replyTask: Task<Void, Never>?
    private var replyPlayer: AVAudioPlayer?

    init(engine: AVAudioEngine, api: any VoiceAPIClient) {
        self.engine = engine
        self.api = api
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, rate: Float) async {
        stop()
        await speakNative(text, rate: rate)
    }

    func speakReply(_ text: String, rate: Float) async {
        guard !Task.isCancelled else { return }
        stop()
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard RussianVoices.selection == RussianVoices.ruslan else {
            await speakNative(cleaned, rate: rate)
            return
        }
        let chunks = Self.splitForSpeech(cleaned, limit: 450)
        let task = Task { @MainActor in
            for chunk in chunks {
                guard !Task.isCancelled else { return }
                let data = try? await api.speechAudio(text: chunk, rate: rate)
                guard !Task.isCancelled else { return }
                guard let data, let player = try? AVAudioPlayer(data: data), player.play() else {
                    await speakNative(chunk, rate: rate)
                    continue
                }
                replyPlayer = player
                defer {
                    player.stop()
                    if replyPlayer === player { replyPlayer = nil }
                }
                while player.isPlaying && !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                }
            }
        }
        replyTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    nonisolated static func splitForSpeech(_ text: String, limit: Int = 450) -> [String] {
        guard text.unicodeScalars.count > limit else { return [text] }
        var chunks: [String] = []
        var remaining = Substring(text).trimmingCharacters(in: .whitespacesAndNewlines)
        while !remaining.isEmpty {
            if remaining.unicodeScalars.count <= limit {
                chunks.append(remaining)
                break
            }
            let endIdx = remaining.unicodeScalars.index(remaining.startIndex, offsetBy: limit)
            let prefix = remaining[..<endIdx]
            let breakIdx = prefix.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" })
                .map { remaining.index(after: $0) }
                ?? prefix.lastIndex(where: { $0.isWhitespace })
                ?? endIdx
            let piece = remaining[..<breakIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            chunks.append(piece.isEmpty ? String(prefix) : piece)
            remaining = remaining[breakIdx...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return chunks.isEmpty ? [text] : chunks
    }

    private func speakNative(_ text: String, rate: Float) async {
        guard !Task.isCancelled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let voice = RussianVoices.preferred() else { return }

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
        replyTask?.cancel()
        replyTask = nil
        replyPlayer?.stop()
        replyPlayer = nil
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

}

enum RussianVoices {
    static let defaultsKey = "replyVoice"
    static let ruslan = "server.ruslan"

    static var selection: String { UserDefaults.standard.string(forKey: defaultsKey) ?? ruslan }

    static var installed: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.split(separator: "-").first?.lowercased() == "ru"
                && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }.sorted {
            if $0.quality != $1.quality { return $0.quality.rawValue > $1.quality.rawValue }
            return $0.identifier < $1.identifier
        }
    }

    static func preferred() -> AVSpeechSynthesisVoice? {
        let voices = installed
        return voices.first { $0.identifier == selection } ?? voices.first ?? AVSpeechSynthesisVoice(language: "ru-RU")
    }

    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return "\(voice.name) · премиум"
        case .enhanced: return "\(voice.name) · улучшенный"
        default: return voice.name
        }
    }
}
