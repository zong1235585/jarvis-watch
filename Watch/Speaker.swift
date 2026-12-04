import AVFAudio
import Foundation

@MainActor
final class Speaker: NSObject, Speaking, AVSpeechSynthesizerDelegate {
    private let isEngineRunning: @MainActor () -> Bool
    private let api: any VoiceAPIClient
    private let synthesizer = AVSpeechSynthesizer()
    private var current: (utterance: AVSpeechUtterance, continuation: CheckedContinuation<Void, Never>)?
    private var replyTask: Task<Void, Never>?
    private var replyPlayer: AVAudioPlayer?
    private var nextReplyPlayer: AVAudioPlayer?

    convenience init(engine: AVAudioEngine, api: any VoiceAPIClient) {
        self.init(api: api) { engine.isRunning }
    }

    init(api: any VoiceAPIClient, isEngineRunning: @escaping @MainActor () -> Bool = { false }) {
        self.api = api
        self.isEngineRunning = isEngineRunning
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String, rate: Float, useHeadphones: Bool) async {
        stop()
        await withStandaloneAudioSessionIfNeeded(useHeadphones: useHeadphones) {
            await speakNative(text, rate: rate)
        }
    }

    func speakReply(_ text: String, rate: Float, useHeadphones: Bool) async {
        await speak(reply: VoiceReply(status: "ok", speech: text), rate: rate, useHeadphones: useHeadphones)
    }

    func speak(reply: VoiceReply, rate: Float, useHeadphones: Bool) async {
        guard !Task.isCancelled else { return }
        stop()
        let cleaned = reply.speech.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        await withStandaloneAudioSessionIfNeeded(useHeadphones: useHeadphones) {
            await speakConfiguredReply(cleaned: cleaned, reply: reply, rate: rate)
        }
    }

    private func withStandaloneAudioSessionIfNeeded<T>(
        useHeadphones: Bool,
        _ operation: () async -> T
    ) async -> T {
        let managedStandalone = !isEngineRunning()
        if managedStandalone {
            try? AudioCapture.configureAudioSession(useHeadphones: useHeadphones)
        }
        defer {
            if managedStandalone, !isEngineRunning() {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        return await operation()
    }

    private func speakConfiguredReply(cleaned: String, reply: VoiceReply, rate: Float) async {
        guard !Task.isCancelled else { return }
        guard RussianVoices.selection == RussianVoices.ruslan else {
            await speakNative(cleaned, rate: rate)
            return
        }
        let serverChunks = (reply.audio_chunks?.isEmpty == false) ? reply.audio_chunks : nil
        let chunks = serverChunks ?? Self.splitForSpeech(cleaned, firstLimit: 160, nextLimit: 450)
        let preloadedChunk0 = reply.audio_b64.flatMap { Data(base64Encoded: $0) }
        let apiClient = api

        let task = Task { @MainActor in
            var prefetched: [Int: Task<Data?, Never>] = [:]
            if let preloadedChunk0, !preloadedChunk0.isEmpty {
                prefetched[0] = Task { preloadedChunk0 }
            }
            func ensurePrefetch(_ index: Int) -> Task<Data?, Never>? {
                guard index < chunks.count else { return nil }
                if let existing = prefetched[index] { return existing }
                let text = chunks[index]
                let fetch = Task<Data?, Never> {
                    try? await apiClient.speechAudio(text: text, rate: rate)
                }
                prefetched[index] = fetch
                return fetch
            }

            if chunks.count > 1 {
                _ = ensurePrefetch(1)
                if chunks.count > 2 { _ = ensurePrefetch(2) }
            }

            var preloadedPlayer: AVAudioPlayer?
            defer {
                prefetched.values.forEach { $0.cancel() }
                preloadedPlayer?.stop()
                nextReplyPlayer?.stop()
                nextReplyPlayer = nil
            }

            for index in chunks.indices {
                guard !Task.isCancelled else { return }
                let chunk = chunks[index]
                if index + 2 < chunks.count { _ = ensurePrefetch(index + 2) }

                let currentPlayer: AVAudioPlayer
                if let ready = preloadedPlayer {
                    currentPlayer = ready
                    preloadedPlayer = nil
                    if !currentPlayer.isPlaying { currentPlayer.play() }
                } else {
                    let data = await ensurePrefetch(index)?.value
                    prefetched.removeValue(forKey: index)
                    guard !Task.isCancelled else { return }
                    guard let data, let player = try? AVAudioPlayer(data: data), player.prepareToPlay(), player.play() else {
                        await speakNative(chunk, rate: rate)
                        continue
                    }
                    currentPlayer = player
                }

                replyPlayer = currentPlayer
                var queuedNextTask = ensurePrefetch(index + 1)
                var preparedNext: AVAudioPlayer?
                var handoffScheduled = false

                while !Task.isCancelled {
                    if let nextTask = queuedNextTask, preparedNext == nil {
                        // Fetch and pre-buffer next player ahead of time cleanly without stalling current playback.
                        if let nextData = await nextTask.value, !Task.isCancelled,
                           let candidate = try? AVAudioPlayer(data: nextData),
                           candidate.prepareToPlay() {
                            preparedNext = candidate
                            prefetched.removeValue(forKey: index + 1)
                        }
                        queuedNextTask = nil
                    }

                    if let candidate = preparedNext, !handoffScheduled {
                        let remaining = currentPlayer.duration - currentPlayer.currentTime
                        if currentPlayer.isPlaying && remaining > 0.015 && remaining <= 0.25 {
                            if candidate.play(atTime: currentPlayer.deviceCurrentTime + remaining) {
                                nextReplyPlayer = candidate
                                preloadedPlayer = candidate
                                handoffScheduled = true
                            }
                        }
                    }

                    if !currentPlayer.isPlaying { break }
                    do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                }

                currentPlayer.stop()
                if replyPlayer === currentPlayer { replyPlayer = nil }
                if let candidate = preparedNext, !handoffScheduled {
                    preloadedPlayer = candidate
                }
            }
        }
        replyTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    nonisolated static func splitForSpeech(_ text: String, limit: Int) -> [String] {
        splitForSpeech(text, firstLimit: limit, nextLimit: limit)
    }

    nonisolated static func splitForSpeech(_ text: String, firstLimit: Int = 160, nextLimit: Int = 450) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.unicodeScalars.count > firstLimit else { return [trimmed] }
        var chunks: [String] = []
        var remaining = trimmed
        var currentLimit = firstLimit
        while !remaining.isEmpty {
            if remaining.unicodeScalars.count <= currentLimit {
                chunks.append(String(remaining))
                break
            }
            let endIdx = remaining.unicodeScalars.index(remaining.startIndex, offsetBy: currentLimit)
            let prefix = remaining[..<endIdx]
            let sentenceIdx = prefix.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" })
                .map { remaining.index(after: $0) }
            let clauseIdx = currentLimit == firstLimit
                ? prefix.lastIndex(where: { $0 == ";" || $0 == ":" || $0 == "," }).map { remaining.index(after: $0) }
                : nil
            let breakIdx = sentenceIdx ?? clauseIdx ?? prefix.lastIndex(where: { $0.isWhitespace }) ?? endIdx
            let piece = remaining[..<breakIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            chunks.append(piece.isEmpty ? String(prefix) : piece)
            remaining = remaining[breakIdx...].trimmingCharacters(in: .whitespacesAndNewlines)
            currentLimit = nextLimit
        }
        return chunks.isEmpty ? [trimmed] : chunks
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
                synthesizer.usesApplicationAudioSession = true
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
        nextReplyPlayer?.stop()
        nextReplyPlayer = nil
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
