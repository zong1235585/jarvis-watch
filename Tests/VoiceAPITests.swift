import Foundation
import XCTest
@testable import JarvisWatch

final class VoiceAPITests: XCTestCase {
    func testDecodeIgnoresFutureFieldsAndFillsMissingValues() throws {
        let json = #"{"status":"ok","speech":"Готово","future":{"schema":2},"timings":{"stt_ms":74,"new_timing":22}}"#
        let reply = try JSONDecoder().decode(VoiceReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.status, "ok")
        XCTAssertEqual(reply.transcript, "")
        XCTAssertEqual(reply.speech, "Готово")
        XCTAssertFalse(reply.listen)
        XCTAssertEqual(reply.timings, VoiceTimings(stt_ms: 74))
    }

    func testDecodeWithNullAndUnknownStatus() throws {
        let json = #"{"status":"future","listen":null,"speech":null,"transcript":null}"#
        let reply = try JSONDecoder().decode(VoiceReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply, VoiceReply(status: "future"))
    }

    func testMissingStatusAndMalformedJSONBehaveDifferently() throws {
        let missingStatus = try JSONDecoder().decode(VoiceReply.self, from: Data("{}".utf8))
        XCTAssertEqual(missingStatus.status, "")
        XCTAssertThrowsError(try JSONDecoder().decode(VoiceReply.self, from: Data("not JSON".utf8)))
    }

    func testMultipartHasExactFieldsBoundaryAndUnmodifiedBinaryPayload() throws {
        let uuid = try XCTUnwrap(UUID(uuidString: "9EC5F6C9-2D4E-4DA3-AC47-D495923F1FBA"))
        let audio = Data([0x00, 0xff, 0x45, 0x0d, 0x0a])
        let multipart = VoiceMultipart(audio: audio, sessionID: uuid, turn: 2, boundary: "Jarvis-Fixture")
        let header = [
            "--Jarvis-Fixture", "Content-Disposition: form-data; name=\"session_id\"", "", uuid.uuidString,
            "--Jarvis-Fixture", "Content-Disposition: form-data; name=\"turn\"", "", "2",
            "--Jarvis-Fixture", "Content-Disposition: form-data; name=\"file\"; filename=\"voice.m4a\"",
            "Content-Type: audio/mp4", "", ""
        ].joined(separator: "\r\n")
        var expected = Data(header.utf8)
        expected.append(audio)
        expected.append(contentsOf: "\r\n--Jarvis-Fixture--\r\n".utf8)
        XCTAssertEqual(multipart.boundary, "Jarvis-Fixture")
        XCTAssertEqual(multipart.data, expected)
    }
}

