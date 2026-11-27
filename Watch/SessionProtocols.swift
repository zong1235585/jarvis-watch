import Foundation

enum SessionState: String {
    case idle, cue, waitingSpeech, recording, processing, speaking, ending, error
}

enum CaptureEvent {
    case level(Double), speechStarted, speechEnded(URL), noiseOnly, noSpeechTimeout, interrupted, failed
}

enum SessionTone { case start, end, error, tick, quietEnd, missed }
enum SessionHaptic { case start, stop, click, success, failure }

@MainActor protocol AudioCapturing: AnyObject {
    func start(onEvent: @escaping @MainActor (CaptureEvent) -> Void) async throws
    func listen(tuning: Tuning, window: TimeInterval)
    func finishRecording()
    func stop()
}

@MainActor protocol CuePlaying: AnyObject {
    func play(_ tone: SessionTone) async
    func haptic(_ signal: SessionHaptic)
    func stop()
}

@MainActor protocol Speaking: AnyObject {
    func speak(_ text: String, rate: Float) async
    func stop()
}

@MainActor protocol VoiceAPIClient {
    func upload(file: URL, sessionID: UUID, turn: Int) async throws -> VoiceReply
    func health() async throws -> String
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
