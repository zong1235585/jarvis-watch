import AVFAudio
import CoreAudioTypes
import Darwin
import Foundation

private enum CaptureFailure: LocalizedError {
    case permissionDenied, unavailable, emptyRecording

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "Разреши доступ к микрофону в настройках часов."
        case .unavailable, .emptyRecording: return "Не удалось записать звук."
        }
    }
}

@MainActor
final class AudioCapture: AudioCapturing {
    private(set) var engine: AVAudioEngine
    let cuePlayer: CuePlayer

    var isEngineRunning: Bool { engine.isRunning }

    init() {
        let engine = AVAudioEngine()
        self.engine = engine
        cuePlayer = CuePlayer(engine: engine, attachOnInit: false)
        needsFreshEngine = true
    }

    private var sessionID: UUID?
    private var sessionActive = false
    private var tapInstalled = false
    private var needsFreshEngine = true
    private var isRebinding = false
    private var useHeadphonesSetting = true
    private var observers: [NSObjectProtocol] = []
    private var inputTask: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var listeningSince: UInt64?
    private var preRoll = AudioPreroll(capacity: 0)
    private var pendingFrame: [Float] = []
    private var writer: MonoM4AWriter?
    private var detector: VoiceActivityDetector?
    private var expectedSampleTime: AVAudioFramePosition?
    private var onEvent: (@MainActor (CaptureEvent) -> Void)?

    private static let frameSize = 800

    nonisolated static func sessionOptions(useHeadphones: Bool) -> AVAudioSession.CategoryOptions {
        useHeadphones ? [.allowBluetoothHFP, .allowBluetoothA2DP] : []
    }

    static func configureAudioSession(
        _ session: AVAudioSession = .sharedInstance(),
        useHeadphones: Bool
    ) throws {
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: sessionOptions(useHeadphones: useHeadphones)
        )
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        try session.setActive(true)
    }

    func start(useHeadphones: Bool, onEvent: @escaping @MainActor (CaptureEvent) -> Void) async throws {
        stop()
        let id = UUID()
        sessionID = id
        useHeadphonesSetting = useHeadphones

        let permitted = await AVAudioApplication.requestRecordPermission()
        guard sessionID == id else { throw CancellationError() }
        do {
            try Task.checkCancellation()
            guard permitted else { throw CaptureFailure.permissionDenied }
            try await startEngineWithRetries(id: id, useHeadphones: useHeadphones, onEvent: onEvent)
        } catch {
            stop()
            throw error
        }
    }

    func ensureReady(useHeadphones: Bool) async throws {
        guard let id = sessionID, let handler = onEvent else { return }
        useHeadphonesSetting = useHeadphones
        if sessionActive, engine.isRunning, tapInstalled { return }
        inputTask?.cancel()
        inputTask = nil
        cleanAudioEngine(deactivateSession: true)
        try await startEngineWithRetries(id: id, useHeadphones: useHeadphones, onEvent: handler)
    }

    private func startEngineWithRetries(
        id: UUID,
        useHeadphones: Bool,
        onEvent: @escaping @MainActor (CaptureEvent) -> Void
    ) async throws {
        // Retry across Siri handoffs and Bluetooth HFP negotiation while rebuilding a clean AVAudioEngine each attempt.
        let retryDelaysNs: [UInt64] = [
            150_000_000, 200_000_000, 250_000_000, 300_000_000, 350_000_000, 450_000_000, 500_000_000
        ]
        var attempt = 0
        while true {
            do {
                let stream = try activateAndStartEngine(useHeadphones: useHeadphones, onEvent: onEvent, id: id)
                inputTask = Task { [weak self] in
                    for await batch in stream {
                        guard let self, self.sessionID == id, !Task.isCancelled else { break }
                        self.receive(batch)
                    }
                }
                break
            } catch {
                cleanAudioEngine(deactivateSession: true)
                guard attempt < retryDelaysNs.count, Self.isTransientActivationError(error) else {
                    throw error
                }
                let delay = retryDelaysNs[attempt]
                attempt += 1
                try await Task.sleep(nanoseconds: delay)
                guard sessionID == id else { throw CancellationError() }
                try Task.checkCancellation()
            }
        }
    }

    private func activateAndStartEngine(
        useHeadphones: Bool,
        onEvent: @escaping @MainActor (CaptureEvent) -> Void,
        id: UUID
    ) throws -> AsyncStream<CapturedSamples> {
        let session = AVAudioSession.sharedInstance()
        try Self.configureAudioSession(session, useHeadphones: useHeadphones)
        sessionActive = true

        // Always create and attach AVAudioEngine AFTER AVAudioSession activates on the live route.
        if needsFreshEngine {
            let fresh = AVAudioEngine()
            engine = fresh
            cuePlayer.reattach(to: fresh)
            needsFreshEngine = false
        }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard input.inputFormat(forBus: 0).channelCount > 0,
              format.channelCount > 0, format.sampleRate > 0,
              format.commonFormat == .pcmFormatFloat32 else {
            throw CaptureFailure.unavailable
        }
        converter = nil
        if format.sampleRate != MonoM4AWriter.sampleRate {
            guard let monoInput = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1),
                  let monoOutput = AVAudioFormat(standardFormatWithSampleRate: MonoM4AWriter.sampleRate, channels: 1),
                  let sampleConverter = AVAudioConverter(from: monoInput, to: monoOutput) else {
                throw CaptureFailure.unavailable
            }
            sampleConverter.primeMethod = .none
            converter = sampleConverter
        }

        self.onEvent = onEvent

        let (stream, continuation) = AsyncStream.makeStream(of: CapturedSamples.self, bufferingPolicy: .bufferingNewest(64))
        input.installTap(onBus: 0, bufferSize: 1_024, format: format, block: Self.makeTap(continuation))
        tapInstalled = true
        engine.prepare()
        try engine.start()
        observeInterruptions(session: session, id: id)
        return stream
    }

    static func isTransientActivationError(_ error: Error) -> Bool {
        if let captureError = error as? CaptureFailure {
            return captureError == .unavailable
        }
        let nsError = error as NSError
        guard nsError.domain == NSOSStatusErrorDomain else { return false }
        let transientCodes: Set<Int> = [
            Int(AVAudioSession.ErrorCode.siriIsRecording.rawValue),
            Int(AVAudioSession.ErrorCode.cannotStartRecording.rawValue),
            Int(AVAudioSession.ErrorCode.cannotStartPlaying.rawValue),
            Int(AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue),
            Int(AVAudioSession.ErrorCode.resourceNotAvailable.rawValue),
            Int(AVAudioSession.ErrorCode.mediaServicesFailed.rawValue),
            Int(AVAudioSession.ErrorCode.sessionNotActive.rawValue),
            Int(AVAudioSession.ErrorCode.expiredSession.rawValue),
            Int(AVAudioSession.ErrorCode.incompatibleCategory.rawValue),
            Int(AVAudioSession.ErrorCode.insufficientPriority.rawValue),
            -10868,
            -10875,
            -10851,
        ]
        return transientCodes.contains(nsError.code)
    }

    func listen(tuning: Tuning, window: TimeInterval) {
        useHeadphonesSetting = tuning.useHeadphones
        if sessionActive, !engine.isRunning, tapInstalled {
            try? engine.start()
        }
        if (!sessionActive || !engine.isRunning || !tapInstalled),
           let id = sessionID, let handler = onEvent {
            inputTask?.cancel()
            inputTask = nil
            cleanAudioEngine(deactivateSession: true)
            if let stream = try? activateAndStartEngine(useHeadphones: tuning.useHeadphones, onEvent: handler, id: id) {
                inputTask = Task { [weak self] in
                    for await batch in stream {
                        guard let self, self.sessionID == id, !Task.isCancelled else { break }
                        self.receive(batch)
                    }
                }
            }
        }
        guard sessionActive, engine.isRunning, tapInstalled else {
            onEvent?(.failed)
            return
        }
        discardRecording()
        // Include the onset-confirmation frames as well as the audio preceding the first syllable.
        let capacity = Int(((tuning.preRoll + tuning.onset) * MonoM4AWriter.sampleRate).rounded(.up))
        preRoll = AudioPreroll(capacity: capacity)
        detector = VoiceActivityDetector(tuning: tuning, window: window)
        expectedSampleTime = nil
        converter?.reset()
        // Tap buffers can already be queued when the listening gate opens.
        listeningSince = mach_absolute_time()
    }

    private func beginRecording() throws {
        guard sessionActive, writer == nil else { throw CaptureFailure.unavailable }
        writer = try MonoM4AWriter(preRoll: preRoll)
        preRoll.clear()
    }

    func finishRecording() {
        guard let event = detector?.finishRecording() else { return }
        do {
            try handle(event)
        } catch {
            fail(.failed)
        }
    }

    private func closeRecording() throws -> URL {
        guard let writer else { throw CaptureFailure.emptyRecording }
        self.writer = nil
        do {
            try writer.append(pendingFrame)
            pendingFrame.removeAll(keepingCapacity: true)
            return try writer.finish()
        } catch {
            writer.discard()
            throw error
        }
    }

    private func discardRecording() {
        writer?.discard()
        writer = nil
        preRoll.clear()
        pendingFrame.removeAll(keepingCapacity: true)
    }

    private func cleanAudioEngine(deactivateSession: Bool = true) {
        onEvent = nil
        cuePlayer.stopImmediately()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
        needsFreshEngine = true
        converter = nil
        if deactivateSession, sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
    }

    func stop() {
        sessionID = nil
        listeningSince = nil
        detector = nil
        inputTask?.cancel()
        inputTask = nil

        cuePlayer.stop()
        cleanAudioEngine()
        discardRecording()
    }

    private nonisolated static func makeTap(
        _ continuation: AsyncStream<CapturedSamples>.Continuation
    ) -> AVAudioNodeTapBlock {
        { buffer, time in
            guard let channels = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            let stride = buffer.stride
            let samples = [Float](unsafeUninitializedCapacity: frameCount) { destination, count in
                if channelCount == 1, stride == 1, let base = destination.baseAddress {
                    base.initialize(from: channels[0], count: frameCount)
                } else {
                    let gain = 1 / Float(channelCount)
                    for frame in 0..<frameCount {
                        var sum: Float = 0
                        for channel in 0..<channelCount {
                            sum += channels[channel][frame * stride]
                        }
                        destination.initializeElement(at: frame, to: sum * gain)
                    }
                }
                count = frameCount
            }
            let hostTime = time.isHostTimeValid ? time.hostTime : mach_absolute_time()
            continuation.yield(CapturedSamples(samples: samples, hostTime: hostTime,
                                               sampleTime: time.isSampleTimeValid ? time.sampleTime : nil))
        }
    }

    private func receive(_ batch: CapturedSamples) {
        guard let started = listeningSince, batch.hostTime >= started, !batch.samples.isEmpty else { return }
        if let time = batch.sampleTime {
            if let expectedSampleTime, expectedSampleTime != time {
                // Resync clock discontinuities cleanly (BT HFP jitter / buffer skip) without aborting active speech.
                if writer == nil && (time < expectedSampleTime || time - expectedSampleTime > 12_000) {
                    preRoll.clear()
                    pendingFrame.removeAll(keepingCapacity: true)
                }
            }
            expectedSampleTime = time + AVAudioFramePosition(batch.samples.count)
        }
        do {
            let samples = try convert(batch.samples)
            var offset = 0
            while offset < samples.count, listeningSince == started {
                let end = min(samples.count, offset + Self.frameSize - pendingFrame.count)
                pendingFrame.append(contentsOf: samples[offset..<end])
                offset = end
                if pendingFrame.count == Self.frameSize {
                    let frame = pendingFrame
                    pendingFrame.removeAll(keepingCapacity: true)
                    try emit(frame)
                }
            }
        } catch {
            fail(.failed)
        }
    }

    private func convert(_ samples: [Float]) throws -> [Float] {
        guard let converter else { return samples }
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(samples.count) * ratio).rounded(.up)) + 64
        guard let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity),
              let inputData = input.floatChannelData?[0], let outputData = output.floatChannelData?[0] else {
            throw CaptureFailure.unavailable
        }

        var offset = 0
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { requested, inputStatus in
            let count = min(Int(requested), samples.count - offset)
            guard count > 0 else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            input.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { source in
                if let base = source.baseAddress {
                    inputData.update(from: base + offset, count: count)
                }
            }
            offset += count
            inputStatus.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error else { throw CaptureFailure.unavailable }
        return Array(UnsafeBufferPointer(start: outputData, count: Int(output.frameLength)))
    }

    private func emit(_ frame: [Float]) throws {
        if let writer {
            try writer.append(frame)
        } else {
            preRoll.append(frame)
        }

        let meanSquare = frame.reduce(0.0) { sum, sample in
            sum + Double(sample) * Double(sample)
        } / Double(frame.count)
        let decibels = 10 * log10(max(meanSquare, 1e-16))
        onEvent?(.level(min(1, max(0, (decibels + 65) / 65))))
        if let event = detector?.process(levelDb: decibels, duration: Double(frame.count) / MonoM4AWriter.sampleRate) {
            try handle(event)
        }
    }

    private func handle(_ event: VoiceActivityEvent) throws {
        switch event {
        case .speechStarted:
            try beginRecording()
            onEvent?(.speechStarted)
        case .speechEnded:
            listeningSince = nil
            let file = try closeRecording()
            onEvent?(.speechEnded(file))
        case .noiseOnly:
            discardRecording()
            onEvent?(.noiseOnly)
        case .noSpeechTimeout:
            listeningSince = nil
            onEvent?(.noSpeechTimeout)
        }
    }

    private func rebindCaptureIfIdle(id: UUID) {
        guard sessionID == id, !isRebinding, writer == nil, let handler = onEvent else { return }
        isRebinding = true
        defer { isRebinding = false }
        let wasListening = listeningSince != nil
        let savedDetector = detector
        let savedPreRoll = preRoll
        inputTask?.cancel()
        inputTask = nil
        cleanAudioEngine(deactivateSession: false)
        do {
            let stream = try activateAndStartEngine(useHeadphones: useHeadphonesSetting, onEvent: handler, id: id)
            inputTask = Task { [weak self] in
                for await batch in stream {
                    guard let self, self.sessionID == id, !Task.isCancelled else { break }
                    self.receive(batch)
                }
            }
            detector = savedDetector
            preRoll = savedPreRoll
            pendingFrame.removeAll(keepingCapacity: true)
            expectedSampleTime = nil
            if wasListening {
                listeningSince = mach_absolute_time()
            }
        } catch {
            fail(.interrupted)
        }
    }

    private func observeInterruptions(session: AVAudioSession, id: UUID) {
        let center = NotificationCenter.default
        let initialRoute = AudioRoute(session.currentRoute)
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in
                    if self?.sessionID == id { self?.fail(.interrupted) }
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.sessionID == id else { return }
                    self.needsFreshEngine = true
                    self.fail(.interrupted)
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                Task { @MainActor in
                    guard let self, self.sessionID == id else { return }
                    if reason == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue {
                        self.fail(.interrupted)
                        return
                    }
                    let route = AudioRoute(AVAudioSession.sharedInstance().currentRoute)
                    guard route != initialRoute else { return }
                    if self.writer == nil {
                        self.rebindCaptureIfIdle(id: id)
                    } else if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                        self.fail(.interrupted)
                    }
                }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.sessionID == id, !self.engine.isRunning else { return }
                    if self.writer == nil {
                        self.rebindCaptureIfIdle(id: id)
                    } else {
                        self.fail(.interrupted)
                    }
                }
            }
        ]
    }

    private func fail(_ event: CaptureEvent) {
        let callback = onEvent
        onEvent = nil
        listeningSince = nil
        detector = nil
        discardRecording()
        callback?(event)
    }
}

private struct CapturedSamples: Sendable {
    let samples: [Float]
    let hostTime: UInt64
    let sampleTime: AVAudioFramePosition?
}

private struct AudioRoute: Equatable, Sendable {
    let inputs: [String]
    let outputs: [String]

    init(_ route: AVAudioSessionRouteDescription) {
        inputs = route.inputs.map(\.uid)
        outputs = route.outputs.map(\.uid)
    }
}

struct AudioPreroll {
    private var storage: [Float]
    private var next = 0
    private var count = 0

    init(capacity: Int) {
        storage = Array(repeating: 0, count: max(0, capacity))
    }

    var samples: [Float] {
        guard count > 0 else { return [] }
        let first = (next + storage.count - count) % storage.count
        let untilWrap = min(count, storage.count - first)
        var ordered = Array(storage[first..<(first + untilWrap)])
        ordered.append(contentsOf: storage.prefix(count - untilWrap))
        return ordered
    }

    mutating func append(_ samples: [Float]) {
        guard !storage.isEmpty else { return }
        for sample in samples.suffix(storage.count) {
            storage[next] = sample
            next = (next + 1) % storage.count
            count = min(count + 1, storage.count)
        }
    }

    mutating func clear() {
        next = 0
        count = 0
    }
}

final class MonoM4AWriter {
    static let sampleRate = 16_000.0

    private let url: URL
    private let file: AVAudioFile
    private var frameCount = 0

    init(preRoll: AudioPreroll) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        url = path
        do {
            file = try AVAudioFile(forWriting: path, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: Self.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            try? FileManager.default.removeItem(at: path)
            throw error
        }
        do {
            try append(preRoll.samples)
        } catch {
            discard()
            throw error
        }
    }

    func append(_ samples: [Float]) throws {
        guard !samples.isEmpty else { return }
        let length = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: length),
              let destination = buffer.floatChannelData?[0] else { throw CaptureFailure.unavailable }
        buffer.frameLength = length
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { destination.update(from: base, count: samples.count) }
        }
        try file.write(from: buffer)
        frameCount += samples.count
    }

    func finish() throws -> URL {
        guard frameCount > 0 else { throw CaptureFailure.emptyRecording }
        file.close()
        return url
    }

    func discard() {
        file.close()
        try? FileManager.default.removeItem(at: url)
    }
}
