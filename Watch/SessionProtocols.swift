import Foundation

enum SessionState: String {
    case idle, cue, waitingSpeech, recording, processing, speaking, ending, error
}

enum CaptureEvent {
    case level(Double), speechStarted, speechEnded(URL), noiseOnly, noSpeechTimeout, interrupted, failed
}

enum SessionTone { case start, end, error, quietEnd, missed }
enum SessionHaptic { case start, stop, click, success, failure }

enum VoiceCaptureMode: String, Sendable {
    case normal, dictation
}

@MainActor protocol AudioCapturing: AnyObject {
    func start(useHeadphones: Bool, onEvent: @escaping @MainActor (CaptureEvent) -> Void) async throws
    func ensureReady(useHeadphones: Bool) async throws
    func listen(tuning: Tuning, window: TimeInterval)
    func finishRecording()
    func stop()
}

extension AudioCapturing {
    func start(onEvent: @escaping @MainActor (CaptureEvent) -> Void) async throws {
        try await start(useHeadphones: true, onEvent: onEvent)
    }
    func ensureReady(useHeadphones: Bool) async throws {}
}

@MainActor protocol CuePlaying: AnyObject {
    func play(_ tone: SessionTone) async
    func startThinking()
    func haptic(_ signal: SessionHaptic)
    func stop()
}

@MainActor protocol Speaking: AnyObject {
    func speak(_ text: String, rate: Float, useHeadphones: Bool) async
    func speakReply(_ text: String, rate: Float, useHeadphones: Bool) async
    func speak(reply: VoiceReply, rate: Float, useHeadphones: Bool) async
    func stop()
}

extension Speaking {
    func speak(_ text: String, rate: Float) async {
        await speak(text, rate: rate, useHeadphones: true)
    }
    func speakReply(_ text: String, rate: Float) async {
        await speak(text, rate: rate, useHeadphones: true)
    }
    func speakReply(_ text: String, rate: Float, useHeadphones: Bool) async {
        await speak(text, rate: rate, useHeadphones: useHeadphones)
    }
    func speak(reply: VoiceReply, rate: Float) async {
        await speak(reply: reply, rate: rate, useHeadphones: true)
    }
    func speak(reply: VoiceReply, rate: Float, useHeadphones: Bool) async {
        await speakReply(reply.speech, rate: rate, useHeadphones: useHeadphones)
    }
}

@MainActor protocol VoiceAPIClient {
    func warmUp() async
    func upload(file: URL, sessionID: UUID, turn: Int) async throws -> VoiceReply
    func upload(file: URL, sessionID: UUID, turn: Int, mode: VoiceCaptureMode, ttsRate: Float) async throws -> VoiceReply
    func pollJob(id: String) async throws -> VoiceReply
    func pollJob(id: String, afterSeq: Int, waitSeconds: Double) async throws -> VoiceReply
    func cancelJob(id: String) async
    func health() async throws -> String
    func speechAudio(text: String, rate: Float) async throws -> Data
}

extension VoiceAPIClient {
    func warmUp() async {}
    func upload(file: URL, sessionID: UUID, turn: Int, mode: VoiceCaptureMode, ttsRate: Float) async throws -> VoiceReply {
        try await upload(file: file, sessionID: sessionID, turn: turn)
    }
    func pollJob(id: String) async throws -> VoiceReply { throw VoiceAPIError.invalidResponse }
    func pollJob(id: String, afterSeq: Int, waitSeconds: Double) async throws -> VoiceReply {
        try await pollJob(id: id)
    }
    func cancelJob(id: String) async {}
    func speechAudio(text: String, rate: Float) async throws -> Data { throw VoiceAPIError.notConfigured }
}

@MainActor protocol PhoneCalling: AnyObject {
    func loadContacts() async -> ContactsLoadResult
    func dial(url: URL) async -> Bool
    func setURLOpener(_ opener: (@MainActor (URL) async -> Bool)?)
}

extension PhoneCalling {
    func setURLOpener(_ opener: (@MainActor (URL) async -> Bool)?) {}
}

@MainActor protocol SessionClock {
    var now: TimeInterval { get }
    func sleep(until deadline: TimeInterval) async throws
}

struct SystemSessionClock: SessionClock {
    private let origin: ContinuousClock.Instant
    nonisolated init() { origin = .now }

    var now: TimeInterval {
        let delta = origin.duration(to: .now).components
        return Double(delta.seconds) + Double(delta.attoseconds) / 1e18
    }

    func sleep(until deadline: TimeInterval) async throws {
        try await ContinuousClock().sleep(until: origin.advanced(by: .seconds(deadline)))
    }
}
