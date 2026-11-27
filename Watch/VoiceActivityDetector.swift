import Foundation

enum VoiceActivityEvent: Equatable {
    case speechStarted
    case speechEnded
    case noSpeechTimeout
    case noiseOnly
}

/// Counts audio-frame time from the opening of one listening window.
struct VoiceActivityDetector {
    private enum State: Equatable {
        case waiting
        case recording
        case finished
    }

    private static let minimumLevelDb: Double = -120
    private static let timeTolerance: TimeInterval = 1e-9

    private let tuning: Tuning
    private let window: TimeInterval
    private var state: State = .waiting
    private var calibrationLevels: [Double] = []
    private var onsetDuration: TimeInterval = 0
    private var silenceDuration: TimeInterval = 0

    /// Includes time spent evaluating short bursts rejected as noise.
    private(set) var elapsedListening: TimeInterval = 0
    private(set) var recordedDuration: TimeInterval = 0
    private(set) var speechDuration: TimeInterval = 0
    private(set) var noiseFloorDb: Double?

    var hasMinimumSpeech: Bool {
        Self.reaches(speechDuration, tuning.minSpeech)
    }

    var speechThresholdDb: Double {
        max((noiseFloorDb ?? Self.minimumLevelDb) + tuning.marginDB, tuning.floorDB)
    }

    var releaseThresholdDb: Double {
        speechThresholdDb - tuning.hysteresisDB
    }

    init(tuning: Tuning, window: TimeInterval) {
        self.tuning = tuning
        self.window = window
    }

    mutating func process(levelDb: Double, duration: TimeInterval) -> VoiceActivityEvent? {
        guard state != .finished, duration.isFinite, duration > 0,
              !levelDb.isNaN, levelDb != .infinity else {
            return nil
        }

        let level = max(Self.minimumLevelDb, min(0, levelDb))
        let startTime = elapsedListening
        elapsedListening += duration
        switch state {
        case .waiting:
            return waitForSpeech(level: level, startTime: startTime, duration: duration)
        case .recording:
            return record(level: level, duration: duration)
        case .finished:
            return nil
        }
    }

    private mutating func waitForSpeech(
        level: Double,
        startTime: TimeInterval,
        duration: TimeInterval
    ) -> VoiceActivityEvent? {
        let inWindow = min(duration, max(0, window - startTime))
        let calibration = calibrate(level: level, from: startTime, duration: inWindow)
        let eligible = inWindow - calibration

        if eligible > Self.timeTolerance {
            if level > speechThresholdDb {
                onsetDuration += eligible
                if Self.reaches(onsetDuration, tuning.onset) {
                    recordedDuration = onsetDuration
                    speechDuration = onsetDuration
                    silenceDuration = 0
                    state = .recording
                    return .speechStarted
                }
            } else {
                onsetDuration = 0
                if level <= releaseThresholdDb, let floor = noiseFloorDb {
                    let blend = 1 - pow(1 - tuning.adaptation, eligible / 0.05)
                    noiseFloorDb = floor + (level - floor) * blend
                }
            }
        }

        if Self.reaches(elapsedListening, window) {
            state = .finished
            return .noSpeechTimeout
        }
        return nil
    }

    private mutating func calibrate(
        level: Double,
        from startTime: TimeInterval,
        duration: TimeInterval
    ) -> TimeInterval {
        guard noiseFloorDb == nil else { return 0 }
        let calibration = min(duration, max(0, tuning.calibration - startTime))
        if calibration > Self.timeTolerance {
            calibrationLevels.append(level)
        }
        if Self.reaches(startTime + duration, tuning.calibration) {
            let sorted = calibrationLevels.sorted()
            let middle = sorted.count / 2
            if sorted.isEmpty {
                noiseFloorDb = Self.minimumLevelDb
            } else if sorted.count.isMultiple(of: 2) {
                noiseFloorDb = (sorted[middle - 1] + sorted[middle]) / 2
            } else {
                noiseFloorDb = sorted[middle]
            }
            calibrationLevels.removeAll()
        }
        return calibration
    }

    private mutating func record(level: Double, duration: TimeInterval) -> VoiceActivityEvent? {
        let hasVoice = level > releaseThresholdDb
        let recordingRemaining = max(0, tuning.maxRecording - recordedDuration)
        let silenceRemaining = max(0, tuning.silenceTimeout - silenceDuration)
        let usable = min(duration, hasVoice ? recordingRemaining : min(recordingRemaining, silenceRemaining))

        recordedDuration += usable
        if hasVoice {
            speechDuration += usable
            silenceDuration = 0
        } else {
            silenceDuration += usable
        }

        guard Self.reaches(silenceDuration, tuning.silenceTimeout)
                || Self.reaches(recordedDuration, tuning.maxRecording) else {
            return nil
        }

        return finishRecording()
    }

    /// A manual send applies the same minimum-speech check as the silence and length limits.
    mutating func finishRecording() -> VoiceActivityEvent? {
        guard state == .recording else { return nil }
        if hasMinimumSpeech {
            state = .finished
            return .speechEnded
        }

        onsetDuration = 0
        silenceDuration = 0
        recordedDuration = 0
        speechDuration = 0
        state = .waiting
        return .noiseOnly
    }

    private static func reaches(_ value: TimeInterval, _ target: TimeInterval) -> Bool {
        value >= target - timeTolerance
    }
}
