import Foundation
import XCTest
@testable import JarvisWatch

final class VoiceActivityDetectorTests: XCTestCase {
    private let frame: TimeInterval = 0.05

    func testSilenceTimesOutAtTheEndOfEachListeningWindow() {
        let tuning = Tuning()
        for window in [tuning.initialWait, tuning.followUpWindow] {
            var detector = VoiceActivityDetector(tuning: tuning, window: window)
            let frameCount = Int((window / frame).rounded())

            XCTAssertEqual(feed(-85, count: frameCount - 1, to: &detector), [])
            XCTAssertEqual(detector.process(levelDb: -85, duration: frame), .noSpeechTimeout)
            XCTAssertEqual(detector.elapsedListening, window, accuracy: 1e-8)
            XCTAssertNil(detector.process(levelDb: -20, duration: frame))
            XCTAssertEqual(detector.recordedDuration, 0)
        }
    }

    func testOnsetMustBeContinuousAndBriefPausesDoNotEndSpeech() {
        let tuning = Tuning()
        var detector = VoiceActivityDetector(tuning: tuning, window: tuning.initialWait)
        XCTAssertEqual(feed(-80, count: 10, to: &detector), [])
        XCTAssertEqual(feed(-26, count: 2, to: &detector), [])
        XCTAssertNil(detector.process(levelDb: -80, duration: frame))
        XCTAssertEqual(feed(-26, count: 2, to: &detector), [])
        XCTAssertEqual(detector.process(levelDb: -26, duration: frame), .speechStarted)
        XCTAssertEqual(detector.speechDuration, 0.15, accuracy: 1e-8)
        XCTAssertFalse(detector.hasMinimumSpeech)

        // A softer syllable above release but below onset still counts once speaking.
        XCTAssertEqual(feed(-52, count: 4, to: &detector), [])
        XCTAssertTrue(detector.hasMinimumSpeech)
        XCTAssertEqual(feed(-80, count: 25, to: &detector), [])
        XCTAssertNil(detector.process(levelDb: -30, duration: frame))
        XCTAssertEqual(feed(-80, count: 49, to: &detector), [])
        XCTAssertEqual(detector.process(levelDb: -80, duration: frame), .speechEnded)
        XCTAssertNil(detector.process(levelDb: -80, duration: frame))
    }

    func testShortCoughIsRejectedAndDoesNotRestartTheWindow() {
        let tuning = Tuning()
        var detector = VoiceActivityDetector(tuning: tuning, window: tuning.initialWait)
        XCTAssertEqual(feed(-80, count: 220, to: &detector), [])
        XCTAssertEqual(feed(-20, count: 5, to: &detector), [.speechStarted])
        XCTAssertFalse(detector.hasMinimumSpeech)
        XCTAssertEqual(feed(-80, count: 50, to: &detector), [.noiseOnly])
        XCTAssertEqual(detector.elapsedListening, 13.75, accuracy: 1e-8)
        XCTAssertEqual(detector.recordedDuration, 0)
        XCTAssertEqual(detector.process(levelDb: -80, duration: frame), .noSpeechTimeout)
    }

    func testNewUtteranceCanFollowRejectedCoughInSameWindow() {
        let tuning = Tuning()
        var detector = VoiceActivityDetector(tuning: tuning, window: tuning.initialWait)
        XCTAssertEqual(feed(-80, count: 10, to: &detector), [])
        XCTAssertEqual(feed(-20, count: 5, to: &detector), [.speechStarted])
        XCTAssertEqual(feed(-80, count: 50, to: &detector), [.noiseOnly])
        XCTAssertEqual(feed(-30, count: 7, to: &detector), [.speechStarted])
        XCTAssertTrue(detector.hasMinimumSpeech)
        XCTAssertEqual(feed(-80, count: 50, to: &detector), [.speechEnded])
    }

    func testMedianRejectsACalibrationOutlierOnNoisyBackground() throws {
        let tuning = Tuning()
        var detector = VoiceActivityDetector(tuning: tuning, window: tuning.initialWait)
        XCTAssertEqual(feed(-34, count: 9, to: &detector), [])
        XCTAssertNil(detector.process(levelDb: -8, duration: frame))
        XCTAssertEqual(try XCTUnwrap(detector.noiseFloorDb), -34, accuracy: 1e-8)
        XCTAssertEqual(detector.speechThresholdDb, -22, accuracy: 1e-8)
        XCTAssertEqual(detector.releaseThresholdDb, -25, accuracy: 1e-8)
        XCTAssertEqual(feed(-34, count: 20, to: &detector), [])
        XCTAssertEqual(feed(-12, count: 3, to: &detector), [.speechStarted])
    }

    func testBackgroundAdaptsOnlyToQuietFramesBeforeSpeech() throws {
        let tuning = Tuning()
        var detector = VoiceActivityDetector(tuning: tuning, window: tuning.initialWait)
        XCTAssertEqual(feed(-40, count: 10, to: &detector), [])
        XCTAssertEqual(feed(-34, count: 10, to: &detector), [])
        let updatedFloor = try XCTUnwrap(detector.noiseFloorDb)
        XCTAssertGreaterThan(updatedFloor, -40)
        XCTAssertLessThan(updatedFloor, -38)

        let nearOnset = detector.speechThresholdDb - 1
        XCTAssertEqual(feed(nearOnset, count: 10, to: &detector), [])
        XCTAssertEqual(try XCTUnwrap(detector.noiseFloorDb), updatedFloor, accuracy: 1e-8)
        XCTAssertEqual(feed(-12, count: 10, to: &detector), [.speechStarted])
        XCTAssertEqual(try XCTUnwrap(detector.noiseFloorDb), updatedFloor, accuracy: 1e-8)
    }

    func testRecordingCapEndsContinuousSpeech() {
        let tuning = Tuning()
        var detector = VoiceActivityDetector(tuning: tuning, window: tuning.initialWait)
        XCTAssertEqual(feed(-80, count: 10, to: &detector), [])
        let frameCount = Int((tuning.maxRecording / frame).rounded())

        XCTAssertEqual(feed(-20, count: frameCount - 1, to: &detector), [.speechStarted])
        XCTAssertEqual(detector.process(levelDb: -20, duration: frame), .speechEnded)
        XCTAssertEqual(detector.recordedDuration, tuning.maxRecording, accuracy: 1e-8)
    }

    func testOnsetMustBeConfirmedBeforeInitialDeadline() {
        let tuning = Tuning()
        var detector = VoiceActivityDetector(tuning: tuning, window: tuning.initialWait)
        XCTAssertEqual(feed(-85, count: 238, to: &detector), [])
        XCTAssertNil(detector.process(levelDb: -20, duration: frame))
        XCTAssertEqual(detector.process(levelDb: -20, duration: frame), .noSpeechTimeout)
    }

    func testManualSendRejectsNoiseThenAcceptsAFullUtterance() {
        var detector = VoiceActivityDetector(tuning: Tuning(), window: 12)
        XCTAssertNil(detector.finishRecording())
        XCTAssertEqual(feed(-85, count: 10, to: &detector), [])
        XCTAssertEqual(feed(-15, count: 3, to: &detector), [.speechStarted])
        XCTAssertEqual(detector.finishRecording(), .noiseOnly)
        XCTAssertEqual(feed(-15, count: 7, to: &detector), [.speechStarted])
        XCTAssertEqual(detector.finishRecording(), .speechEnded)
        XCTAssertNil(detector.finishRecording())
    }

    private func feed(
        _ levelDb: Double,
        count: Int,
        to detector: inout VoiceActivityDetector
    ) -> [VoiceActivityEvent] {
        var events: [VoiceActivityEvent] = []
        for _ in 0..<count {
            if let event = detector.process(levelDb: levelDb, duration: frame) {
                events.append(event)
            }
        }
        return events
    }
}
