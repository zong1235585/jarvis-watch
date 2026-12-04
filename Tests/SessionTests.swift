import XCTest
#if canImport(SwiftUI) && os(watchOS)
import SwiftUI
#endif
@testable import JarvisWatch

@MainActor private final class ManualClock: SessionClock {
    private(set) var now = 0.0
    private var sleepers: [UUID: (TimeInterval, CheckedContinuation<Void, Error>)] = [:]

    func sleep(until deadline: TimeInterval) async throws {
        try Task.checkCancellation()
        guard deadline > now else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { sleepers[id] = (deadline, $0) }
        } onCancel: {
            Task { @MainActor in
                self.sleepers.removeValue(forKey: id)?.1.resume(throwing: CancellationError())
            }
        }
    }

    func advance(by seconds: TimeInterval) {
        now += seconds
        for id in sleepers.compactMap({ $0.value.0 <= now ? $0.key : nil }) {
            sleepers.removeValue(forKey: id)?.1.resume()
        }
    }
}

@MainActor private final class TestAudio: AudioCapturing {
    var handle: (@MainActor (CaptureEvent) -> Void)?
    var windows: [Double] = []
    var starts = 0
    var readyChecks = 0
    var stops = 0
    var manualFinishes = 0
    var headphonesSettings: [Bool] = []

    func start(useHeadphones: Bool, onEvent: @escaping @MainActor (CaptureEvent) -> Void) async throws {
        starts += 1
        headphonesSettings.append(useHeadphones)
        handle = onEvent
    }
    func ensureReady(useHeadphones: Bool) async throws {
        readyChecks += 1
        headphonesSettings.append(useHeadphones)
    }
    func listen(tuning: Tuning, window: TimeInterval) { windows.append(window) }
    func finishRecording() { manualFinishes += 1 }
    func stop() { stops += 1 }
}

@MainActor private final class TestSpeaker: Speaking {
    var lines: [String] = []
    var replies: [VoiceReply] = []
    var headphonesSettings: [Bool] = []
    var hold = false
    private var waiting: CheckedContinuation<Void, Never>?

    func speak(_ text: String, rate: Float, useHeadphones: Bool) async {
        lines.append(text)
        headphonesSettings.append(useHeadphones)
        if hold { await withCheckedContinuation { waiting = $0 } }
    }
    func speakReply(_ text: String, rate: Float, useHeadphones: Bool) async {
        await speak(reply: VoiceReply(status: "ok", speech: text), rate: rate, useHeadphones: useHeadphones)
    }
    func speak(reply: VoiceReply, rate: Float, useHeadphones: Bool) async {
        replies.append(reply)
        await speak(reply.speech, rate: rate, useHeadphones: useHeadphones)
    }
    func stop() {
        let continuation = waiting
        waiting = nil
        continuation?.resume()
    }
}

@MainActor private final class TestCues: CuePlaying {
    var tones: [SessionTone] = []
    var haptics: [SessionHaptic] = []
    var thinkingStarts = 0
    var isThinking = false
    func play(_ tone: SessionTone) async { tones.append(tone) }
    func startThinking() { thinkingStarts += 1; isThinking = true }
    func haptic(_ signal: SessionHaptic) { haptics.append(signal) }
    func stop() { isThinking = false }
}

@MainActor private final class TestAPI: VoiceAPIClient {
    var reply: VoiceReply?
    var pollOutcomes: [Result<VoiceReply, Error>] = []
    var requests: [(UUID, Int)] = []
    var modes: [VoiceCaptureMode] = []
    var pollSeqs: [(String, Int, Double)] = []
    var cancelledJobIDs: [String] = []
    var cancelled = false
    var pending: CheckedContinuation<VoiceReply, Error>?
    func upload(file: URL, sessionID: UUID, turn: Int) async throws -> VoiceReply {
        try await upload(file: file, sessionID: sessionID, turn: turn, mode: .normal, ttsRate: 0.5)
    }
    func upload(file: URL, sessionID: UUID, turn: Int, mode: VoiceCaptureMode, ttsRate: Float) async throws -> VoiceReply {
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        requests.append((sessionID, turn))
        modes.append(mode)
        if let reply { return reply }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { pending = $0 }
        } onCancel: {
            Task { @MainActor in
                self.cancelled = true
                self.pending?.resume(throwing: CancellationError())
                self.pending = nil
            }
        }
    }
    func pollJob(id: String) async throws -> VoiceReply {
        try await pollJob(id: id, afterSeq: 0, waitSeconds: 0)
    }
    func pollJob(id: String, afterSeq: Int, waitSeconds: Double) async throws -> VoiceReply {
        pollSeqs.append((id, afterSeq, waitSeconds))
        guard !pollOutcomes.isEmpty else { return VoiceReply(status: "end", speech: "Готово") }
        return try pollOutcomes.removeFirst().get()
    }
    func cancelJob(id: String) async {
        cancelledJobIDs.append(id)
    }
    func health() async throws -> String { "connected" }
}

@MainActor private final class TestPhoneCaller: PhoneCalling {
    var contactsResult: ContactsLoadResult = .authorized([])
    var dialedURLs: [URL] = []
    var dialResult = true

    func loadContacts() async -> ContactsLoadResult { contactsResult }
    func dial(url: URL) async -> Bool {
        dialedURLs.append(url)
        return dialResult
    }
}

@MainActor private final class FollowupBox {
    var values: [Bool] = []
}

@MainActor private final class Harness {
    let audio = TestAudio()
    let clock = ManualClock()
    let speaker = TestSpeaker()
    let cues = TestCues()
    let api = TestAPI()
    let caller = TestPhoneCaller()
    let followupBox = FollowupBox()
    var callFollowups: [Bool] { followupBox.values }
    var tuning = Tuning()
    let controller: SessionController
    init() {
        let box = followupBox
        controller = SessionController(
            audio: audio,
            speaker: speaker,
            cues: cues,
            api: api,
            clock: clock,
            caller: caller,
            onCallFollowup: { box.values.append($0) }
        )
        tuning.cueToRecordDelay = 0
        tuning.tail = 0
    }
    func open() async {
        controller.start(tuning: tuning)
        await until { self.controller.state == .waitingSpeech }
    }
    @discardableResult func utterance() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2]).write(to: file)
        audio.handle?(.speechStarted)
        audio.handle?(.speechEnded(file))
        return file
    }
    func response(_ status: String, speech: String, listen: Bool,
                  transcript: String = "фраза",
                  action: (type: String, target: String)? = nil) throws {
        var json: [String: Any] = ["status": status, "transcript": transcript, "speech": speech,
                                   "listen": listen, "timings": ["stt_ms": 5, "llm_ms": 12]]
        if let action {
            json["action"] = ["type": action.type, "target": action.target]
        }
        api.reply = try JSONDecoder().decode(VoiceReply.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

@MainActor private func until(file: StaticString = #filePath, line: UInt = #line,
                              _ condition: @MainActor () -> Bool) async {
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    while !condition() {
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            XCTFail("Timed out waiting for state", file: file, line: line)
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

final class SessionTests: XCTestCase {
    @MainActor func testCancelledQueuedStartAndUploadHaveNoSideEffects() async throws {
        let h = Harness()
        h.controller.start(tuning: h.tuning)
        h.controller.interrupt()
        await h.open()
        XCTAssertEqual(h.audio.starts, 1)
        let file = try h.utterance()
        h.controller.tap(tuning: h.tuning)
        await until { h.controller.state == .idle }
        XCTAssertTrue(h.api.requests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor func testPendingJobPollsProgressAndSurvivesTransientNetworkErrors() async throws {
        let h = Harness()
        h.tuning.tail = 0.2
        h.api.reply = VoiceReply(
            status: "pending",
            transcript: "Найди заметку",
            job_id: "job-1",
            progress: "Передаю запрос…"
        )
        h.api.pollOutcomes = [
            .success(VoiceReply(status: "pending", transcript: "Найди заметку", job_id: "job-1",
                                progress: "Работаю с заметками Obsidian…")),
            .failure(VoiceAPIError.temporaryServer),
            .success(VoiceReply(status: "ok", transcript: "Найди заметку", speech: "Заметка найдена.",
                                listen: true, timings: VoiceTimings(stt_ms: 100, llm_ms: 4200))),
        ]
        await h.open()
        try h.utterance()
        await until { h.controller.progressMessage == "Передаю запрос…" }
        h.clock.advance(by: 1.0)
        await until { h.controller.progressMessage == "Работаю с заметками Obsidian…" }
        h.clock.advance(by: 1.0)
        await until { h.controller.progressMessage == "Восстанавливаю связь…" }
        try await Task.sleep(nanoseconds: 10_000_000)
        h.clock.advance(by: 0.5)
        try await Task.sleep(nanoseconds: 10_000_000)
        h.clock.advance(by: 1.0)
        await until { h.controller.state == .speaking }
        XCTAssertEqual(h.speaker.lines, ["Заметка найдена."])
        XCTAssertFalse(h.speaker.lines.contains("Секунду"))
        h.clock.advance(by: h.tuning.tail)
        await until { h.controller.turn == 2 }
        h.controller.interrupt()
    }

    @MainActor func testCancelDuringPendingJobNotifiesServer() async throws {
        let h = Harness()
        h.api.reply = VoiceReply(status: "pending", transcript: "Сложный запрос", job_id: "job-cancel", progress: "Думаю…")
        await h.open()
        try h.utterance()
        await until { h.controller.progressMessage == "Думаю…" }
        h.controller.tap(tuning: h.tuning)
        await until { h.controller.state == .idle }
        await until { h.api.cancelledJobIDs == ["job-cancel"] }
    }

    @MainActor func testFollowUpUsesSameEngineAndSessionWithIncrementedTurn() async throws {
        let h = Harness()
        try h.response("ok", speech: "Ответ", listen: true)
        await h.open()
        let first = try h.utterance()
        await until { h.controller.state == .waitingSpeech && h.controller.turn == 2 }
        XCTAssertEqual(h.audio.windows, [12, 10])
        XCTAssertEqual(h.audio.starts, 1)
        XCTAssertEqual(h.speaker.lines, ["Ответ"])
        XCTAssertEqual(h.controller.transcript, "фраза")
        XCTAssertEqual(h.controller.timeline.serverTimings?.stt_ms, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        try h.response("ok", speech: "Второй ответ", listen: false)
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.audio.readyChecks, 1)
        XCTAssertEqual(h.api.requests.map { $0.1 }, [1, 2])
        XCTAssertEqual(Set(h.api.requests.map { $0.0 }).count, 1)
        XCTAssertEqual(h.audio.stops, 1)
        XCTAssertEqual(h.speaker.lines, ["Ответ", "Второй ответ"])
        let names = h.controller.timeline.entries.map { $0.name }
        for name in ["cue_played", "speech_started", "speech_ended", "upload_started",
                     "upload_finished", "tts_started", "tts_finished"] {
            XCTAssertTrue(names.contains(name))
        }
    }

    @MainActor func testEmptyAndEndOverrideListen() async throws {
        for status in ["end", "empty"] {
            let h = Harness()
            try h.response(status, speech: "Пока.", listen: true)
            await h.open()
            try h.utterance()
            await until { h.controller.state == .idle }
            XCTAssertEqual(h.audio.windows.count, 1)
            XCTAssertEqual(h.speaker.lines, status == "end" ? ["Пока."] : [])
            XCTAssertEqual(h.cues.tones.last, status == "end" ? .end : .quietEnd)
        }
    }

    @MainActor func testServerErrorSpeaksGivenTextAndAllowsNewSession() async throws {
        let h = Harness()
        try h.response("error", speech: "Ошибка сервера", listen: true)
        await h.open()
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.controller.lastError, "Ошибка сервера")
        XCTAssertEqual(h.speaker.lines, ["Ошибка сервера"])
        XCTAssertTrue(h.cues.haptics.contains(.failure))
        await h.open()
        XCTAssertTrue(h.controller.lastError.isEmpty)
        try h.response("error", speech: "", listen: false)
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.speaker.lines.last, "Что-то пошло не так")
        XCTAssertEqual(Set(h.api.requests.map { $0.0 }).count, 2)
    }

    @MainActor func testSilentInitialWindowDoesNotUpload() async {
        let h = Harness()
        await h.open()
        h.clock.advance(by: h.tuning.initialWait)
        await until { h.controller.state == .idle }
        XCTAssertTrue(h.api.requests.isEmpty)
        XCTAssertTrue(h.speaker.lines.isEmpty)
        XCTAssertEqual(h.cues.tones.last, .missed)
    }

    @MainActor func testSilentFollowUpEndsQuietlyWithoutSecondUpload() async throws {
        let h = Harness()
        try h.response("ok", speech: "", listen: true)
        await h.open()
        try h.utterance()
        await until { h.controller.turn == 2 }
        h.audio.handle?(.noSpeechTimeout)
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.api.requests.count, 1)
        XCTAssertEqual(h.cues.tones.last, .quietEnd)
    }

    @MainActor func testNoiseDoesNotExtendOriginalWindow() async {
        let h = Harness()
        await h.open()
        h.clock.advance(by: 11)
        h.audio.handle?(.speechStarted)
        h.audio.handle?(.noiseOnly)
        XCTAssertEqual(h.controller.state, .waitingSpeech)
        h.clock.advance(by: 1)
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.audio.windows.count, 1)
        XCTAssertTrue(h.api.requests.isEmpty)
    }

    @MainActor func testTapCancelsPendingUploadAndDeletesFile() async throws {
        let h = Harness()
        await h.open()
        let file = try h.utterance()
        await until { h.api.requests.count == 1 }
        h.controller.tap(tuning: h.tuning)
        await until { h.controller.state == .idle && h.api.cancelled }
        XCTAssertTrue(h.speaker.lines.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor func testRecordingTapAndMaximumSessionWithNoMoreAudioFrames() async {
        let h = Harness()
        await h.open()
        h.audio.handle?(.speechStarted)
        h.controller.tap(tuning: h.tuning)
        XCTAssertEqual(h.audio.manualFinishes, 1)
        h.clock.advance(by: h.tuning.maxSession)
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.audio.stops, 1)
        XCTAssertTrue(h.api.requests.isEmpty)
    }

    @MainActor func testInterruptionAndLateEventFromPreviousSession() async throws {
        let h = Harness()
        await h.open()
        let stale = h.audio.handle
        h.audio.handle?(.interrupted)
        XCTAssertEqual(h.controller.state, .idle)
        await h.open()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        stale?(.interrupted)
        stale?(.speechEnded(file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(h.controller.state, .waitingSpeech)
        h.controller.interrupt()
    }

    @MainActor func testProcessingFeedbackRunsWithoutFillerAndTimeoutCancelsRequest() async throws {
        let h = Harness()
        await h.open()
        try h.utterance()
        await until { !h.api.requests.isEmpty }
        h.clock.advance(by: 10)
        await until { h.cues.haptics.filter { $0 == .click }.count > 1 }
        XCTAssertEqual(h.cues.thinkingStarts, 1)
        XCTAssertTrue(h.cues.isThinking)
        XCTAssertTrue(h.speaker.lines.isEmpty)
        h.clock.advance(by: h.tuning.processingTimeout)
        await until { h.controller.state == .idle && h.api.cancelled }
        XCTAssertFalse(h.cues.isThinking)
        XCTAssertEqual(h.speaker.lines, ["Сервер не ответил"])
    }

    @MainActor func testTurningOffProcessingSoundKeepsUploadSilent() async throws {
        let h = Harness()
        h.tuning.processingSound = false
        await h.open()
        try h.utterance()
        await until { !h.api.requests.isEmpty }
        XCTAssertEqual(h.cues.thinkingStarts, 0)
        h.controller.interrupt()
        await until { h.api.cancelled }
    }

    @MainActor func testSpeakingTapStopsSpeechAndPreventsFollowUp() async throws {
        let h = Harness()
        try h.response("ok", speech: "Длинный ответ", listen: true)
        await h.open()
        h.speaker.hold = true
        try h.utterance()
        await until { h.speaker.lines.count == 1 }
        XCTAssertEqual(h.controller.state, .speaking)
        h.controller.tap(tuning: h.tuning)
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.controller.turn, 1)
    }

    @MainActor func testTailStartsAfterSpeechCompletion() async throws {
        let h = Harness()
        h.tuning.tail = 0.4
        try h.response("ok", speech: "Ответ", listen: true)
        await h.open()
        h.speaker.hold = true
        try h.utterance()
        await until { h.speaker.lines.count == 1 }
        h.clock.advance(by: 2)
        XCTAssertEqual(h.audio.windows.count, 1)
        h.speaker.stop()
        await until { h.controller.timeline.entries.last?.name == "tts_finished" }
        h.clock.advance(by: 0.4)
        await until { h.controller.turn == 2 }
        h.controller.interrupt()
    }

    @MainActor func testCallActionSingleMatchSpeaksLocallyAndDialsTelURL() async throws {
        let h = Harness()
        h.caller.contactsResult = .authorized([
            DialContact(displayName: "Папа", givenName: "Папа",
                        phones: [DialPhone(label: "мобильный", number: "+7 (999) 111-22-33")]),
        ])
        try h.response("ok", speech: "Для звонков обновите приложение на часах.", listen: false,
                       transcript: "Позвони папе", action: ("call", "папе"))
        await h.open()
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.speaker.lines, ["Звоню: Папа."])
        XCTAssertEqual(h.controller.speech, "Звоню: Папа.")
        XCTAssertEqual(h.caller.dialedURLs.map(\.absoluteString), ["tel:+79991112233"])
    }

    @MainActor func testCallActionAmbiguousContactsResolvesOnFollowupTurn() async throws {
        let h = Harness()
        h.caller.contactsResult = .authorized([
            DialContact(id: "1", displayName: "Саня Горовой", givenName: "Саня", familyName: "Горовой",
                        phones: [DialPhone(number: "+79992223344")]),
            DialContact(id: "2", displayName: "Саня Иванов", givenName: "Саня", familyName: "Иванов",
                        phones: [DialPhone(number: "+79995556677")]),
        ])
        try h.response("ok", speech: "Для звонков обновите приложение на часах.", listen: false,
                       transcript: "Позвони Сане", action: ("call", "Сане"))
        await h.open()
        try h.utterance()
        await until { h.controller.state == .waitingSpeech && h.controller.turn == 2 }
        XCTAssertTrue(h.speaker.lines[0].contains("Нашла два контакта"))
        XCTAssertTrue(h.callFollowups.contains(true))

        try h.response("ok", speech: "", listen: false, transcript: "Горовому")
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.speaker.lines.last, "Звоню: Саня Горовой.")
        XCTAssertEqual(h.caller.dialedURLs.map(\.absoluteString), ["tel:+79992223344"])
        XCTAssertEqual(h.callFollowups.last, false)
    }

    @MainActor func testCallActionDeniedContactsSpeaksPermissionHint() async throws {
        let h = Harness()
        h.caller.contactsResult = .accessDenied
        try h.response("ok", speech: "Обновите", listen: false,
                       transcript: "Позвони маме", action: ("call", "маме"))
        await h.open()
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.speaker.lines, ["Разрешите доступ к контактам на часах в настройках."])
        XCTAssertTrue(h.caller.dialedURLs.isEmpty)
    }

    @MainActor func testCallActionDialFailureShowsError() async throws {
        let h = Harness()
        h.caller.dialResult = false
        try h.response("ok", speech: "Обновите", listen: false,
                       transcript: "Позвони +7 999 000 11 22", action: ("call", "+7 999 000 11 22"))
        await h.open()
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.controller.lastError, "Не удалось открыть звонок")
        XCTAssertEqual(h.caller.dialedURLs.map(\.absoluteString), ["tel:+79990001122"])
    }

    @MainActor func testDictationModeSendsDictationHeaderAndForwardsInlineAudio() async throws {
        let h = Harness()
        h.api.reply = VoiceReply(
            status: "ok", transcript: "Купить лампочки", speech: "Записал в заметки.",
            listen: true, audio_b64: Data("stub".utf8).base64EncodedString(),
            audio_chunks: ["Записал в заметки."]
        )
        h.controller.startDictation(tuning: h.tuning)
        await until { h.controller.state == .waitingSpeech }
        XCTAssertEqual(h.controller.captureMode, .dictation)
        try h.utterance()
        await until { h.controller.state == .waitingSpeech && h.controller.turn == 2 }
        XCTAssertEqual(h.api.modes, [.dictation])
        XCTAssertNotNil(h.speaker.replies.first?.audio_b64)
        h.controller.interrupt()
        XCTAssertEqual(h.controller.captureMode, .normal)
    }

    @MainActor func testHeadphonesPreferencePropagatesToAudioAndSpeaker() async throws {
        let h = Harness()
        h.tuning.useHeadphones = false
        try h.response("end", speech: "Ответ только через часы.", listen: false)
        await h.open()
        try h.utterance()
        await until { h.controller.state == .idle }
        XCTAssertEqual(h.audio.headphonesSettings, [false])
        XCTAssertEqual(h.speaker.headphonesSettings, [false])

        await h.controller.testSpeech(tuning: h.tuning)
        h.tuning.useHeadphones = true
        await h.controller.testSpeech(tuning: h.tuning)
        XCTAssertEqual(h.speaker.headphonesSettings, [false, false, true])
    }
}

#if canImport(SwiftUI) && os(watchOS)
final class ForegroundLaunchTests: XCTestCase {
    @MainActor func testColdAndWarmOpenStartOnceWhileInactiveTransitionsDoNot() {
        var launch = ForegroundLaunch()
        func handle(_ phase: ScenePhase) -> Bool {
            launch.shouldStart(phase: phase, requested: false, autoStart: true)
        }

        XCTAssertFalse(handle(.inactive))
        XCTAssertTrue(handle(.active))
        XCTAssertFalse(handle(.inactive))
        XCTAssertFalse(handle(.active))
        XCTAssertFalse(handle(.background))
        XCTAssertFalse(handle(.inactive))
        XCTAssertTrue(handle(.active))
        XCTAssertFalse(handle(.active))
    }

    @MainActor func testDisabledAutostartStillAllowsAnExplicitRequestWhenActive() {
        var launch = ForegroundLaunch()
        XCTAssertFalse(launch.shouldStart(phase: .active, requested: false, autoStart: false))
        XCTAssertFalse(launch.shouldStart(phase: .background, requested: false, autoStart: false))
        XCTAssertFalse(launch.shouldStart(phase: .inactive, requested: true, autoStart: false))
        XCTAssertTrue(launch.shouldStart(phase: .active, requested: true, autoStart: false))
        XCTAssertFalse(launch.shouldStart(phase: .active, requested: false, autoStart: true))
        XCTAssertTrue(launch.shouldStart(phase: .active, requested: true, autoStart: false))
    }

    @MainActor func testWarmOpenPreservesRecordingAndRestartsAnIdleMicrophone() async {
        let h = Harness()
        var launch = ForegroundLaunch()
        func handle(_ phase: ScenePhase) {
            if launch.shouldStart(phase: phase, requested: false, autoStart: true) {
                h.controller.start(tuning: h.tuning)
            }
        }

        handle(.active)
        await until { h.controller.state == .waitingSpeech }
        h.audio.handle?(.speechStarted)
        handle(.background)
        handle(.active)
        XCTAssertEqual(h.controller.state, .recording)
        XCTAssertEqual(h.audio.starts, 1)
        XCTAssertEqual(h.audio.stops, 0)

        h.controller.interrupt()
        XCTAssertEqual(h.controller.state, .idle)
        handle(.background)
        handle(.active)
        await until { h.controller.state == .waitingSpeech }
        XCTAssertEqual(h.audio.starts, 2)
        h.controller.interrupt()
    }
}
#endif
