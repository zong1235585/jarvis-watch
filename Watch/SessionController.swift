import Foundation
#if canImport(Combine)
import Combine
#else
// The portable test target runs the same controller without SwiftUI's observation layer.
protocol ObservableObject: AnyObject {}
@propertyWrapper struct Published<Value> { var wrappedValue: Value }
#endif

@MainActor final class SessionController: ObservableObject {
    @Published private(set) var state = SessionState.idle
    @Published private(set) var transcript = ""
    @Published private(set) var speech = ""
    @Published private(set) var lastError = ""
    @Published private(set) var healthStatus = ""
    @Published private(set) var progressMessage = ""
    @Published private(set) var level = 0.0
    @Published private(set) var turn = 0
    @Published private(set) var timeline = DebugTimeline()
    @Published private(set) var captureMode: VoiceCaptureMode = .normal

    private let audio: any AudioCapturing
    private let speaker: any Speaking
    private let cues: any CuePlaying
    private let api: any VoiceAPIClient
    private let clock: any SessionClock
    private let caller: any PhoneCalling
    private let onSessionActive: (Bool) -> Void
    private let onCallFollowup: (Bool) -> Void
    private var tuning = Tuning()
    private var sessionID: UUID?
    private var activeFile: URL?
    private var stageTask: Task<Void, Never>?
    private var sessionLimit: Task<Void, Never>?
    private var listenLimit: Task<Void, Never>?
    private var listenDeadline = 0.0
    private var feedback: [Task<Void, Never>] = []
    private var lastVoiceEnd: TimeInterval?
    private var testingSpeech = false
    private var pendingCall: PendingCallState?
    private var callRetries = 0
    private var activeJobID: String?
    private var warmUpTask: Task<Void, Never>?

    init(audio: any AudioCapturing, speaker: any Speaking, cues: any CuePlaying,
         api: any VoiceAPIClient, clock: any SessionClock = SystemSessionClock(),
         caller: (any PhoneCalling)? = nil,
         onSessionActive: @escaping (Bool) -> Void = { _ in },
         onCallFollowup: @escaping (Bool) -> Void = { _ in }) {
        self.audio = audio
        self.speaker = speaker
        self.cues = cues
        self.api = api
        self.clock = clock
        self.caller = caller ?? SystemPhoneCaller()
        self.onSessionActive = onSessionActive
        self.onCallFollowup = onCallFollowup
    }

    func setURLOpener(_ opener: (@MainActor (URL) async -> Bool)?) {
        caller.setURLOpener(opener)
    }

    func tap(tuning: Tuning) {
        switch state {
        case .idle: start(tuning: tuning)
        case .recording: audio.finishRecording()
        case .cue, .waitingSpeech, .processing, .speaking: end()
        case .ending, .error: break
        }
    }

    func startDictation(tuning: Tuning) {
        start(tuning: tuning, mode: .dictation)
    }

    func start(tuning: Tuning) {
        start(tuning: tuning, mode: .normal)
    }

    func start(tuning: Tuning, mode: VoiceCaptureMode) {
        guard state == .idle else { return }
        speaker.stop()
        testingSpeech = false
        self.tuning = tuning
        captureMode = mode
        lastVoiceEnd = nil
        clearPendingCall()
        let id = UUID()
        sessionID = id
        turn = 1
        level = 0
        transcript = ""
        speech = ""
        lastError = ""
        progressMessage = ""
        timeline = DebugTimeline(start: clock.now)
        mark("session_started")
        state = .cue
        onSessionActive(true)
        sessionLimit = timer(after: tuning.maxSession) { [weak self] in
            guard let self, self.sessionID == id else { return }
            self.mark("session_limit")
            self.reset()
        }
        let warmClient = api
        warmUpTask?.cancel()
        warmUpTask = Task { await warmClient.warmUp() }
        stageTask = Task {
            guard isAt(.cue, id) else { return }
            do {
                try await audio.start(useHeadphones: tuning.useHeadphones) { [weak self] event in
                    guard let self, self.sessionID == id else {
                        if case .speechEnded(let file) = event { Self.remove(file) }
                        return
                    }
                    self.handle(event)
                }
                guard isAt(.cue, id) else { return }
                cues.haptic(.start)
                if tuning.cueMode == .tone || tuning.cueMode == .both {
                    await cues.play(.start)
                }
                guard isAt(.cue, id) else { return }
                if tuning.cueMode == .phrase || tuning.cueMode == .both {
                    await speaker.speak("Слушаю", rate: Float(tuning.ttsRate), useHeadphones: tuning.useHeadphones)
                    guard isAt(.cue, id) else { return }
                    lastVoiceEnd = clock.now
                }
                guard isAt(.cue, id) else { return }
                mark("cue_played")
                let delayEnd = clock.now + tuning.cueToRecordDelay
                try await clock.sleep(until: max(delayEnd, tailDeadline))
                guard isAt(.cue, id) else { return }
                openWindow()
            } catch {
                guard isAt(.cue, id) else { return }
                fail((error as? LocalizedError)?.errorDescription ?? "Не удалось включить микрофон")
            }
        }
    }

    func interrupt() {
        guard sessionID != nil else { return }
        mark("interrupted")
        reset()
    }

    func checkHealth() async {
        healthStatus = "Проверяю…"
        do {
            healthStatus = try await api.health()
        } catch {
            healthStatus = (error as? LocalizedError)?.errorDescription ?? "Нет связи с сервером"
        }
    }

    func testSpeech(tuning: Tuning) async {
        guard state == .idle, !testingSpeech else { return }
        testingSpeech = true
        await speaker.speakReply(
            "Привет! Я Джарвис. Я слушаю, о чём поговорим?",
            rate: Float(tuning.ttsRate),
            useHeadphones: tuning.useHeadphones
        )
        testingSpeech = false
    }

    private func handle(_ event: CaptureEvent) {
        switch event {
        case .level(let value):
            if state == .recording || state == .waitingSpeech { level = value }
        case .speechStarted where state == .waitingSpeech:
            state = .recording
            mark("speech_started")
        case .speechEnded(let file):
            guard state == .recording, let id = sessionID else {
                Self.remove(file)
                return
            }
            mark("speech_ended")
            beginUpload(file, id: id)
        case .noiseOnly where state == .recording:
            mark("noise_only")
            state = .waitingSpeech
            if clock.now >= listenDeadline { endForSilence() }
        case .noSpeechTimeout where state == .waitingSpeech:
            endForSilence()
        case .interrupted: interrupt()
        case .failed:
            guard state != .ending, state != .error else { return }
            fail("Не удалось записать звук")
        default: break
        }
    }

    private func openWindow() {
        guard let id = sessionID else { return }
        let window = turn == 1 ? tuning.initialWait : tuning.followUpWindow
        state = .waitingSpeech
        level = 0
        listenDeadline = clock.now + window
        mark("listening")
        listenLimit?.cancel()
        // Audio frames can stop arriving. Bound the window by wall time as well as VAD time.
        listenLimit = timer(after: window) { [weak self] in
            guard let self, self.isAt(.waitingSpeech, id) else { return }
            self.endForSilence()
        }
        audio.listen(tuning: tuning, window: window)
    }

    private func endForSilence() {
        mark("no_speech_timeout")
        end(turn == 1 ? .missed : .quietEnd)
    }

    private func beginUpload(_ file: URL, id: UUID) {
        listenLimit?.cancel()
        state = .processing
        level = 0
        progressMessage = "Отправка…"
        activeFile = file
        let requestTurn = turn
        let requestMode = captureMode
        let requestRate = Float(tuning.ttsRate)
        cues.haptic(.click)
        mark("upload_started")
        startFeedback(id)
        stageTask = Task {
            guard isAt(.processing, id), turn == requestTurn else { return }
            do {
                var reply = try await api.upload(file: file, sessionID: id, turn: requestTurn,
                                                 mode: requestMode, ttsRate: requestRate)
                guard isAt(.processing, id), turn == requestTurn else { return }
                mark("upload_finished")
                releaseFile()
                if reply.status == "pending", let jobID = reply.job_id, !jobID.isEmpty {
                    activeJobID = jobID
                    transcript = reply.transcript
                    progressMessage = reply.progress ?? "Думаю…"
                    mark("job_started")
                    reply = try await waitForJob(jobID, initialSeq: reply.seq ?? 0, id: id, requestTurn: requestTurn)
                    guard isAt(.processing, id), turn == requestTurn else { return }
                    activeJobID = nil
                    mark("job_finished")
                }
                progressMessage = ""
                stopFeedback()
                accept(reply, id: id)
            } catch is CancellationError {
                return
            } catch {
                guard isAt(.processing, id), turn == requestTurn else { return }
                activeJobID = nil
                progressMessage = ""
                mark("upload_failed")
                fail((error as? LocalizedError)?.errorDescription ?? "Нет связи с сервером")
            }
        }
    }

    private func waitForJob(_ jobID: String, initialSeq: Int, id: UUID, requestTurn: Int) async throws -> VoiceReply {
        var transientErrors = 0
        var lastSeq = initialSeq
        while true {
            try await clock.sleep(until: clock.now + 0.05)
            guard isAt(.processing, id), turn == requestTurn, activeJobID == jobID else {
                throw CancellationError()
            }
            do {
                let polled = try await api.pollJob(id: jobID, afterSeq: lastSeq, waitSeconds: 12)
                guard isAt(.processing, id), turn == requestTurn, activeJobID == jobID else {
                    throw CancellationError()
                }
                transientErrors = 0
                if let seq = polled.seq, seq > lastSeq { lastSeq = seq }
                if polled.status == "pending" {
                    if let progress = polled.progress, !progress.isEmpty {
                        progressMessage = progress
                    }
                    continue
                }
                return polled
            } catch let error as VoiceAPIError {
                guard isAt(.processing, id), turn == requestTurn, activeJobID == jobID else {
                    throw CancellationError()
                }
                switch error {
                case .connection, .timeout, .temporaryServer:
                    transientErrors += 1
                    if transientErrors >= 12 { throw error }
                    progressMessage = "Восстанавливаю связь…"
                    let backoff = min(1.5, 0.5 + Double(transientErrors - 1) * 0.25)
                    try await clock.sleep(until: clock.now + backoff)
                default:
                    throw error
                }
            }
        }
    }

    private func startFeedback(_ id: UUID) {
        if tuning.processingSound { cues.startThinking() }
        feedback.append(repeating(every: tuning.hapticInterval, id: id) { [weak self] in
            self?.cues.haptic(.click)
        })
        feedback.append(timer(after: tuning.processingTimeout) { [weak self] in
            guard let self, self.isAt(.processing, id) else { return }
            self.mark("upload_timeout")
            self.fail("Сервер не ответил")
        })
    }

    private func accept(_ reply: VoiceReply, id: UUID) {
        transcript = reply.transcript
        timeline.serverTimings = reply.timings
        if pendingCall != nil {
            handlePendingCallReply(reply, id: id)
            return
        }
        if reply.status == "ok", let action = reply.action, action.type == "call" {
            handleCallAction(target: action.target, id: id)
            return
        }
        speech = reply.speech
        switch reply.status {
        case "empty": end(.quietEnd)
        case "error": fail(speech.isEmpty ? "Что-то пошло не так" : speech)
        case "ok", "end":
            state = .speaking
            cues.haptic(.success)
            stageTask = Task {
                guard isAt(.speaking, id) else { return }
                if !reply.speech.isEmpty {
                    mark("tts_started")
                    await speaker.speak(reply: reply, rate: Float(tuning.ttsRate), useHeadphones: tuning.useHeadphones)
                    guard isAt(.speaking, id) else { return }
                    mark("tts_finished")
                    lastVoiceEnd = clock.now
                }
                if tailDeadline > clock.now {
                    do { try await clock.sleep(until: tailDeadline) }
                    catch { return }
                }
                guard isAt(.speaking, id) else { return }
                if reply.status == "ok", reply.listen {
                    do {
                        try await audio.ensureReady(useHeadphones: tuning.useHeadphones)
                    } catch {
                        guard isAt(.speaking, id) else { return }
                        fail((error as? LocalizedError)?.errorDescription ?? "Не удалось записать звук")
                        return
                    }
                    guard isAt(.speaking, id) else { return }
                    turn += 1
                    openWindow()
                } else {
                    end()
                }
            }
        default: fail("Что-то пошло не так")
        }
    }

    private func handleCallAction(target: String, id: UUID) {
        clearPendingCall()
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = PhoneMatcher.directNumberTarget(trimmed),
           let url = PhoneMatcher.telURL(for: direct.sanitized) {
            state = .speaking
            cues.haptic(.success)
            stageTask = Task {
                await performDial(spoken: "Звоню на номер \(direct.display).", url: url, id: id)
            }
            return
        }
        guard !trimmed.isEmpty else {
            state = .speaking
            cues.haptic(.success)
            stageTask = Task {
                await finishLocalSpeech("Кому позвонить?", endTone: .end, id: id)
            }
            return
        }

        state = .speaking
        cues.haptic(.success)
        stageTask = Task {
            guard isAt(.speaking, id) else { return }
            let loadResult = await caller.loadContacts()
            guard isAt(.speaking, id) else { return }
            switch loadResult {
            case .disabledInSettings:
                await finishLocalSpeech("Звонки по контактам выключены в настройках Джарвиса.", endTone: .end, id: id)
            case .accessDenied:
                await finishLocalSpeech("Разрешите доступ к контактам на часах в настройках.", endTone: .end, id: id)
            case .authorized(let contacts):
                let match = PhoneMatcher.resolve(target: trimmed, contacts: contacts)
                let spoken = CallPromptFormatter.prompt(for: match, target: trimmed)
                switch match {
                case .emptyTarget, .notFound:
                    await finishLocalSpeech(spoken, endTone: .end, id: id)
                case .directNumber(_, let sanitized), .dial(_, let sanitized):
                    guard let url = PhoneMatcher.telURL(for: sanitized) else {
                        fail("Некорректный номер")
                        return
                    }
                    await performDial(spoken: spoken, url: url, id: id)
                case .ambiguousContacts(let candidates):
                    pendingCall = .chooseContact(candidates)
                    callRetries = 0
                    onCallFollowup(true)
                    await askCallFollowup(spoken: spoken, id: id)
                case .ambiguousNumbers(let contact, let phones):
                    pendingCall = .chooseNumber(contact, phones)
                    callRetries = 0
                    onCallFollowup(true)
                    await askCallFollowup(spoken: spoken, id: id)
                }
            }
        }
    }

    private func handlePendingCallReply(_ reply: VoiceReply, id: UUID) {
        guard let pending = pendingCall else { return }
        switch reply.status {
        case "empty":
            clearPendingCall()
            end(.quietEnd)
        case "error":
            clearPendingCall()
            speech = reply.speech
            fail(speech.isEmpty ? "Что-то пошло не так" : speech)
        case "ok", "end":
            state = .speaking
            cues.haptic(.success)
            stageTask = Task {
                guard isAt(.speaking, id) else { return }
                switch PendingCallResolution.resolve(reply.transcript, for: pending) {
                case .cancelled:
                    clearPendingCall()
                    await finishLocalSpeech("Хорошо, отменила.", endTone: .end, id: id)
                case .dial(let contact, let sanitized):
                    clearPendingCall()
                    guard let url = PhoneMatcher.telURL(for: sanitized) else {
                        fail("Некорректный номер")
                        return
                    }
                    await performDial(spoken: "Звоню: \(contact.displayName).", url: url, id: id)
                case .needNumberChoice(let contact, let phones):
                    pendingCall = .chooseNumber(contact, phones)
                    callRetries = 0
                    onCallFollowup(true)
                    let prompt = CallPromptFormatter.prompt(for: .ambiguousNumbers(contact, phones),
                                                          target: contact.displayName)
                    await askCallFollowup(spoken: prompt, id: id)
                case .notUnderstood:
                    if callRetries == 0 && reply.status == "ok" {
                        callRetries = 1
                        onCallFollowup(true)
                        let retryPrompt: String
                        switch pending {
                        case .chooseContact:
                            retryPrompt = "Не поняла. Назовите фамилию, номер по счёту или скажите «отмена»."
                        case .chooseNumber:
                            retryPrompt = "Не поняла. Назовите тип номера, номер по счёту или «отмена»."
                        }
                        await askCallFollowup(spoken: retryPrompt, id: id)
                    } else {
                        clearPendingCall()
                        await finishLocalSpeech("Не поняла выбор, звонок отменён.", endTone: .end, id: id)
                    }
                }
            }
        default:
            clearPendingCall()
            fail("Что-то пошло не так")
        }
    }

    private func performDial(spoken: String, url: URL, id: UUID) async {
        guard isAt(.speaking, id) else { return }
        speech = spoken
        if !spoken.isEmpty {
            mark("tts_started")
            await speaker.speakReply(spoken, rate: Float(tuning.ttsRate), useHeadphones: tuning.useHeadphones)
            guard isAt(.speaking, id) else { return }
            mark("tts_finished")
            lastVoiceEnd = clock.now
        }
        audio.stop()
        cues.stop()
        let accepted = await caller.dial(url: url)
        guard isAt(.speaking, id) else { return }
        if accepted {
            mark("call_started")
            reset()
        } else {
            fail("Не удалось открыть звонок")
        }
    }

    private func askCallFollowup(spoken: String, id: UUID) async {
        guard isAt(.speaking, id) else { return }
        speech = spoken
        if !spoken.isEmpty {
            mark("tts_started")
            await speaker.speakReply(spoken, rate: Float(tuning.ttsRate), useHeadphones: tuning.useHeadphones)
            guard isAt(.speaking, id) else { return }
            mark("tts_finished")
            lastVoiceEnd = clock.now
        }
        if tailDeadline > clock.now {
            do { try await clock.sleep(until: tailDeadline) }
            catch { return }
        }
        guard isAt(.speaking, id) else { return }
        do {
            try await audio.ensureReady(useHeadphones: tuning.useHeadphones)
        } catch {
            guard isAt(.speaking, id) else { return }
            fail((error as? LocalizedError)?.errorDescription ?? "Не удалось записать звук")
            return
        }
        guard isAt(.speaking, id) else { return }
        turn += 1
        openWindow()
    }

    private func finishLocalSpeech(_ text: String, endTone: SessionTone = .end, id: UUID) async {
        guard isAt(.speaking, id) else { return }
        speech = text
        if !text.isEmpty {
            mark("tts_started")
            await speaker.speakReply(text, rate: Float(tuning.ttsRate), useHeadphones: tuning.useHeadphones)
            guard isAt(.speaking, id) else { return }
            mark("tts_finished")
            lastVoiceEnd = clock.now
        }
        end(endTone)
    }

    private func clearPendingCall() {
        pendingCall = nil
        callRetries = 0
        onCallFollowup(false)
    }

    private func end(_ tone: SessionTone = .end) {
        guard let id = sessionID, state != .ending else { return }
        state = .ending
        cancelStage()
        cues.haptic(.stop)
        stageTask = Task {
            guard isAt(.ending, id) else { return }
            await cues.play(tone)
            guard isAt(.ending, id) else { return }
            reset()
        }
    }

    private func fail(_ message: String) {
        guard let id = sessionID else { return }
        state = .error
        lastError = message
        mark("error")
        cancelStage()
        cues.haptic(.failure)
        stageTask = Task {
            guard isAt(.error, id) else { return }
            await cues.play(.error)
            guard isAt(.error, id) else { return }
            if !message.isEmpty {
                mark("tts_started")
                await speaker.speak(message, rate: Float(tuning.ttsRate), useHeadphones: tuning.useHeadphones)
                guard isAt(.error, id) else { return }
                mark("tts_finished")
            }
            reset()
        }
    }

    private func isAt(_ stage: SessionState, _ id: UUID) -> Bool {
        sessionID == id && state == stage && !Task.isCancelled
    }

    private var tailDeadline: TimeInterval {
        lastVoiceEnd.map { $0 + tuning.tail } ?? 0
    }

    private func timer(after interval: Double, action: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let deadline = clock.now + interval
        return Task { [clock] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard !Task.isCancelled else { return }
            await action()
        }
    }

    private func repeating(every interval: Double, id: UUID,
                           action: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let first = clock.now + interval
        return Task { [weak self, clock] in
            var deadline = first
            while !Task.isCancelled {
                do { try await clock.sleep(until: deadline) } catch { return }
                guard self?.isAt(.processing, id) == true else { return }
                deadline = clock.now + interval
                await action()
            }
        }
    }

    private func cancelStage() {
        if let jobID = activeJobID {
            activeJobID = nil
            let client = api
            Task { await client.cancelJob(id: jobID) }
        }
        progressMessage = ""
        stageTask?.cancel()
        stageTask = nil
        listenLimit?.cancel()
        listenLimit = nil
        stopFeedback()
        releaseFile()
    }

    private func stopFeedback() {
        feedback.forEach { $0.cancel() }
        feedback.removeAll()
        cues.stop()
        speaker.stop()
    }

    private func reset() {
        sessionID = nil
        warmUpTask?.cancel()
        warmUpTask = nil
        sessionLimit?.cancel()
        sessionLimit = nil
        cancelStage()
        audio.stop()
        clearPendingCall()
        captureMode = .normal
        level = 0
        mark("session_finished")
        state = .idle
        onSessionActive(false)
    }

    private func mark(_ name: String) { timeline.record(name, at: clock.now) }
    private static func remove(_ file: URL) { try? FileManager.default.removeItem(at: file) }
    private func releaseFile() {
        if let file = activeFile { Self.remove(file) }
        activeFile = nil
    }
}
