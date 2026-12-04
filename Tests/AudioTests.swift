import AVFAudio
import CoreAudioTypes
import Foundation
import XCTest
@testable import JarvisWatch

final class AudioPrerollTests: XCTestCase {
    @MainActor func testThinkingSoundIsQuietAndLoopsWithoutAnEdge() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(CuePlayer.makeThinkingBuffer(format))
        let samples = UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData?[0]),
                                          count: Int(buffer.frameLength))
        XCTAssertEqual(samples.count, 64_000)
        let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
        XCTAssertGreaterThan(peak, 0.025)
        XCTAssertLessThan(peak, 0.06)
        XCTAssertEqual(samples[0], 0, accuracy: 0.00001)
        XCTAssertEqual(samples[samples.count - 1], 0, accuracy: 0.00001)
        XCTAssertLessThan(meanSquare(samples[0..<2_000]), meanSquare(samples[31_000..<33_000]) / 100)
    }

    func testRingRetainsLatestSamplesInCaptureOrder() {
        var ring = AudioPreroll(capacity: 5)
        ring.append([1, 2, 3])
        ring.append([4, 5, 6, 7])
        XCTAssertEqual(ring.samples, [3, 4, 5, 6, 7])
        ring.clear()
        ring.append([8, 9, 10, 11, 12, 13])
        XCTAssertEqual(ring.samples, [9, 10, 11, 12, 13])
    }

    func testPrerollIsEncodedAtStartOfMonoAACFile() throws {
        let sampleRate = Int(MonoM4AWriter.sampleRate)
        let halfSecond = sampleRate / 2
        let tone = (0..<halfSecond).map { sample in
            Float(0.5 * sin(2 * .pi * 500 * Double(sample) / Double(sampleRate)))
        }
        var ring = AudioPreroll(capacity: halfSecond)
        ring.append(Array(repeating: 0, count: 3_200))
        ring.append(Array(tone.prefix(4_000)))
        ring.append(Array(tone.suffix(4_000)))

        let writer = try MonoM4AWriter(preRoll: ring)
        defer { writer.discard() }
        try writer.append(Array(repeating: 0, count: halfSecond))
        let url = try writer.finish()
        let file = try AVAudioFile(forReading: url)

        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(file.fileFormat.sampleRate, Double(sampleRate))
        XCTAssertEqual(file.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
        XCTAssertLessThanOrEqual(abs(file.length - AVAudioFramePosition(sampleRate)), 1_024)

        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        guard samples.count >= 13_600 else { return XCTFail("AAC output is too short to measure both windows") }
        let before = meanSquare(samples[2_400..<5_600])
        let after = meanSquare(samples[10_400..<13_600])
        XCTAssertGreaterThan(before, 0.03)
        XCTAssertLessThan(after, 0.001)
    }

    @MainActor func testTransientSiriActivationErrorsAreClassifiedForRetry() {
        let retryable: [AVAudioSession.ErrorCode] = [
            .siriIsRecording,
            .cannotStartRecording,
            .cannotStartPlaying,
            .cannotInterruptOthers,
            .resourceNotAvailable,
            .mediaServicesFailed,
            .sessionNotActive,
            .expiredSession,
            .incompatibleCategory,
            .insufficientPriority,
        ]
        for code in retryable {
            let error = NSError(domain: NSOSStatusErrorDomain, code: Int(code.rawValue))
            XCTAssertTrue(AudioCapture.isTransientActivationError(error))
        }
        XCTAssertTrue(AudioCapture.isTransientActivationError(NSError(domain: NSOSStatusErrorDomain, code: -10868)))
        XCTAssertFalse(AudioCapture.isTransientActivationError(
            NSError(domain: NSOSStatusErrorDomain, code: Int(AVAudioSession.ErrorCode.badParam.rawValue))
        ))
        XCTAssertFalse(AudioCapture.isTransientActivationError(URLError(.cannotConnectToHost)))
    }

    @MainActor func testAudioCaptureAndCuePlayerReattachCleanlyAcrossFreshEngines() {
        let capture = AudioCapture()
        let firstEngine = capture.engine
        let secondEngine = AVAudioEngine()
        capture.cuePlayer.reattach(to: secondEngine)
        capture.cuePlayer.reattach(to: firstEngine)
        capture.stop()
        XCTAssertFalse(capture.isEngineRunning)
    }

    func testAudioSessionOptionsRespectHeadphonesPreference() {
        XCTAssertEqual(
            AudioCapture.sessionOptions(useHeadphones: true),
            [.allowBluetoothHFP, .allowBluetoothA2DP]
        )
        XCTAssertEqual(AudioCapture.sessionOptions(useHeadphones: false), [])
    }

    func testTuningReadsAndDefaultsUseHeadphonesPreference() {
        let suiteName = "AudioTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(Tuning(defaults: defaults).useHeadphones)
        defaults.set(false, forKey: Tuning.useHeadphonesKey)
        XCTAssertFalse(Tuning(defaults: defaults).useHeadphones)
        defaults.set(true, forKey: Tuning.useHeadphonesKey)
        XCTAssertTrue(Tuning(defaults: defaults).useHeadphones)
    }

    private func meanSquare(_ samples: Slice<UnsafeBufferPointer<Float>>) -> Float {
        samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
    }
}
