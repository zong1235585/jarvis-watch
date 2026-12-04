import Foundation
import XCTest
@testable import JarvisWatch

final class VoiceAPITests: XCTestCase {
    func testLocationIsRoundedAndCalendarCanReportAnEmptyDayWithoutHealth() throws {
        let instant = Date(timeIntervalSince1970: 86400)
        let location = WatchLocation(latitude: 55.7558, longitude: -18.166, measuredAt: instant)
        let day = WatchCalendar(from: instant, to: instant.addingTimeInterval(86400), events: [], truncated: false)
        let snapshot = WatchVoiceContext(timeZone: "UTC", metrics: [:], calendar: day, location: location)
        let body = VoiceMultipart(audio: Data([42]), sessionID: UUID(), turn: 1, context: snapshot)
        let line = try XCTUnwrap(String(decoding: body.data, as: UTF8.self)
            .components(separatedBy: "\r\n").first { $0.hasPrefix("{") })
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let area = try XCTUnwrap(record["location"] as? [String: Any])
        XCTAssertEqual(area["latitude"] as? Double, 55.8)
        XCTAssertEqual(area["longitude"] as? Double, -18.2)
        XCTAssertEqual(area["measured_at"] as? String, "1970-01-02T00:00:00Z")
        let calendar = try XCTUnwrap(record["calendar"] as? [String: Any])
        XCTAssertEqual(calendar["from"] as? String, "1970-01-02T00:00:00Z")
        XCTAssertEqual(calendar["to"] as? String, "1970-01-03T00:00:00Z")
        XCTAssertEqual((calendar["events"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(calendar["truncated"] as? Bool, false)
    }

    func testContextIsOptionalAndKeepsUnitsAndSampleTime() throws {
        let id = UUID(), empty = WatchVoiceContext(timeZone: "Europe/Moscow", metrics: [:])
        func body(_ context: WatchVoiceContext?) -> String {
            let multipart = VoiceMultipart(audio: Data([42]), sessionID: id, turn: 1,
                                           context: context, boundary: "sample")
            return String(decoding: multipart.data, as: UTF8.self)
        }
        XCTAssertEqual(body(nil), body(empty))
        let instant = Date(timeIntervalSince1970: 86400)
        let measured = WatchMetric(value: 76, unit: "bpm", measuredAt: instant)
        let daily = WatchMetric(value: 2.75, unit: "km", measuredAt: instant,
                                periodStart: instant.addingTimeInterval(-10800))
        let snapshot = WatchVoiceContext(timeZone: "Europe/Moscow",
                                        metrics: ["heart_rate": measured, "cycling_distance_today": daily])
        let json = try XCTUnwrap(body(snapshot).components(separatedBy: "\r\n").first { $0.hasPrefix("{") })
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let fields = try XCTUnwrap(record["metrics"] as? [String: [String: Any]])
        XCTAssertEqual(record["time_zone"] as? String, "Europe/Moscow")
        XCTAssertEqual(fields["heart_rate"]?["measured_at"] as? String, "1970-01-02T00:00:00Z")
        XCTAssertNil(fields["heart_rate"]?["period_start"])
        XCTAssertEqual(fields["cycling_distance_today"]?["value"] as? Double, 2.75)
        XCTAssertEqual(fields["cycling_distance_today"]?["unit"] as? String, "km")
        XCTAssertEqual(fields["cycling_distance_today"]?["period_start"] as? String, "1970-01-01T21:00:00Z")
        XCTAssertNil(fields["steps_today"])
        let broken = WatchMetric(value: .nan, unit: "bpm", measuredAt: instant)
        XCTAssertEqual(body(WatchVoiceContext(timeZone: "UTC", metrics: ["heart_rate": broken])), body(nil))
    }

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
        XCTAssertNil(missingStatus.action)
        XCTAssertThrowsError(try JSONDecoder().decode(VoiceReply.self, from: Data("not JSON".utf8)))
    }

    func testDecodeClientCallActionAndCallFollowupContext() throws {
        let json = #"{"status":"ok","transcript":"Позвони папе","speech":"Обновите","listen":false,"action":{"type":"call","target":"папе"}}"#
        let reply = try JSONDecoder().decode(VoiceReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.action, ClientAction(type: "call", target: "папе"))

        let followup = WatchVoiceContext(timeZone: "Europe/Moscow", metrics: [:], callFollowup: true)
        let multipart = VoiceMultipart(audio: Data([1, 2]), sessionID: UUID(), turn: 2,
                                       context: followup, boundary: "CallFollowup")
        let body = String(decoding: multipart.data, as: UTF8.self)
        let contextLine = try XCTUnwrap(body.components(separatedBy: "\r\n").first { $0.hasPrefix("{") })
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contextLine.utf8)) as? [String: Any])
        XCTAssertEqual(record["call_followup"] as? Bool, true)
    }

    func testValidatedServerURLSupportsHTTPSAndLocalWiFiHTTPOnly() {
        XCTAssertNotNil(VoiceAPI.validatedServerURL("https://myjarvis.ru.tuna.am"))
        XCTAssertNotNil(VoiceAPI.validatedServerURL("http://192.168.0.103:8000"))
        XCTAssertNotNil(VoiceAPI.validatedServerURL("http://10.0.0.5:8000"))
        XCTAssertNotNil(VoiceAPI.validatedServerURL("http://my-pc.local:8000"))
        XCTAssertNil(VoiceAPI.validatedServerURL("http://example.com"))
        XCTAssertNil(VoiceAPI.validatedServerURL("ftp://192.168.0.103:8000"))
    }

    func testRichWatchContextAndLongSpeechChunking() throws {
        let instant = Date(timeIntervalSince1970: 86400)
        let rich = WatchVoiceContext(
            timeZone: "Europe/Moscow",
            metrics: ["hrv_sdnn": WatchMetric(value: 44, unit: "ms", measuredAt: instant)],
            location: WatchLocation(latitude: 45.1987, longitude: 33.3612, measuredAt: instant, exact: true),
            device: WatchDeviceInfo(batteryState: "unplugged", lowPowerMode: false),
            sleep: WatchSleepSummary(totalMinutes: 420, deepMinutes: 70, remMinutes: 90, coreMinutes: 260, awakeMinutes: 12),
            workout: WatchWorkoutSummary(activity: "бег", durationMinutes: 35, energyKcal: 290, distanceKm: 5.2),
            motion: WatchMotionSummary(state: "walking", confidence: "high"),
            reminders: [WatchReminder(title: "Позвонить папе", due: instant, list: "Семья", priority: 1)]
        )
        let multipart = VoiceMultipart(audio: Data([1, 2]), sessionID: UUID(), turn: 1, context: rich, boundary: "Rich")
        let body = String(decoding: multipart.data, as: UTF8.self)
        let line = try XCTUnwrap(body.components(separatedBy: "\r\n").first { $0.hasPrefix("{") })
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual((record["sleep"] as? [String: Any])?["total_minutes"] as? Int, 420)
        XCTAssertEqual((record["workout"] as? [String: Any])?["activity"] as? String, "бег")
        XCTAssertEqual((record["motion"] as? [String: Any])?["state"] as? String, "walking")
        XCTAssertEqual((record["location"] as? [String: Any])?["exact"] as? Bool, true)

        let longText = Array(repeating: "Это длинное предложение для проверки разбивки.", count: 15).joined(separator: " ")
        let chunks = Speaker.splitForSpeech(longText, firstLimit: 160, nextLimit: 450)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertLessThanOrEqual(chunks[0].unicodeScalars.count, 160)
        XCTAssertTrue(chunks.dropFirst().allSatisfy { $0.unicodeScalars.count <= 450 })

        let json = """
        {"status":"pending","job_id":"abc","seq":3,"progress":"Читаю…","audio_chunks":["Раз.","Два."]}
        """
        let decoded = try JSONDecoder().decode(VoiceReply.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.seq, 3)
        XCTAssertEqual(decoded.audio_chunks, ["Раз.", "Два."])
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

    func testCueModeTitlesAndEndpointMergingPrecedence() {
        XCTAssertEqual(CueMode.allCases.map(\.title), ["Тон", "«Слушаю»", "Тон и голос", "Без звука"])

        let merged = Config.mergedEndpoints(
            localOverride: "",
            httpsOverride: "https://custom.cloudpub.ru",
            bundledLocal: "http://192.168.0.103:8000",
            bundledPublic: "https://old.tuna.am"
        )
        XCTAssertEqual(merged.map(\.absoluteString), [
            "http://192.168.0.103:8000",
            "https://custom.cloudpub.ru",
            "https://old.tuna.am"
        ])

        let overridden = Config.mergedEndpoints(
            localOverride: "http://192.168.1.50:8000",
            httpsOverride: "",
            bundledLocal: "http://192.168.0.103:8000",
            bundledPublic: "https://pub.cloudpub.ru"
        )
        XCTAssertEqual(overridden.map(\.absoluteString), [
            "http://192.168.1.50:8000",
            "https://pub.cloudpub.ru"
        ])
    }

    @MainActor func testVoiceAPIFastLocalProbeFailoverAndSpeechFallback() async throws {
        let log = TransportRecorder()
        let endpoints = Config.mergedEndpoints(
            bundledLocal: "http://192.168.0.103:8000",
            bundledPublic: "https://watch.cloudpub.ru"
        )
        let api = VoiceAPI(
            endpoints: { endpoints },
            token: String(repeating: "a", count: 32),
            transport: { request, _ in
                let url = try XCTUnwrap(request.url)
                log.record(url)
                if url.host == "192.168.0.103" {
                    throw URLError(.cannotConnectToHost)
                }
                if url.path == "/voice/jobs/job-42" {
                    let data = Data(#"{"status":"end","transcript":"Тест","speech":"Готово."}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/json"])!
                    return (data, resp)
                }
                if url.path == "/speech" {
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "audio/mp4"])!
                    return (Data([0x00, 0x00, 0x00, 0x18]), resp)
                }
                throw URLError(.badURL)
            }
        )

        let polled = try await api.pollJob(id: "job-42", afterSeq: 0, waitSeconds: 1)
        XCTAssertEqual(polled.speech, "Готово.")
        let audio = try await api.speechAudio(text: "Готово.", rate: 0.5)
        XCTAssertEqual(audio, Data([0x00, 0x00, 0x00, 0x18]))
        let seen = log.urls
        XCTAssertTrue(seen.contains { $0.host == "192.168.0.103" && $0.path == "/health" })
        XCTAssertFalse(seen.contains { $0.host == "192.168.0.103" && $0.path == "/speech" })
    }

    @MainActor func testVoiceAPIRetriesPublicTransientFailuresAndSkipsForeignCaptiveLAN() async throws {
        let log = TransportRecorder()
        let audioFile = FileManager.default.temporaryDirectory.appendingPathComponent("retry-\(UUID().uuidString).m4a")
        try Data([0x01, 0x02, 0x03, 0x04]).write(to: audioFile)
        defer { try? FileManager.default.removeItem(at: audioFile) }

        let lock = NSLock()
        var publicAttempts = 0
        let endpoints = Config.mergedEndpoints(
            bundledLocal: "http://192.168.0.103:8000",
            bundledPublic: "https://swift-walrus-1983.a.tuna.free"
        )
        let api = VoiceAPI(
            endpoints: { endpoints },
            token: String(repeating: "b", count: 32),
            transport: { request, _ in
                let url = try XCTUnwrap(request.url)
                log.record(url)
                if url.host == "192.168.0.103" {
                    // Simulate another device or captive router on external 192.168.0.x Wi-Fi.
                    let html = Data("<html>captive</html>".utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "text/html"])!
                    return (html, resp)
                }
                let attempt: Int = lock.withLock {
                    publicAttempts += 1
                    return publicAttempts
                }
                if url.path == "/voice", attempt == 1 {
                    throw URLError(.networkConnectionLost)
                }
                if url.path == "/voice", attempt == 2 {
                    let resp = HTTPURLResponse(url: url, statusCode: 502, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "text/plain"])!
                    return (Data("Bad Gateway".utf8), resp)
                }
                if url.path == "/voice" {
                    let reply = Data(#"{"status":"end","transcript":"Привет","speech":"Работаю."}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/json"])!
                    return (reply, resp)
                }
                if url.path == "/health" {
                    let ok = Data(#"{"status":"ok","telegram":"connected"}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "application/json"])!
                    return (ok, resp)
                }
                throw URLError(.badURL)
            }
        )

        let reply = try await api.upload(file: audioFile, sessionID: UUID(), turn: 1)
        XCTAssertEqual(reply.speech, "Работаю.")
        XCTAssertEqual(publicAttempts, 3)

        // Subsequent health check stays pinned to the working public endpoint without blocking on captive LAN.
        let beforeHealthCount = log.urls.count
        let status = try await api.health()
        XCTAssertTrue(status.contains("Сервер на связи"))
        let healthURLs = Array(log.urls.dropFirst(beforeHealthCount))
        XCTAssertEqual(healthURLs.map(\.host), ["swift-walrus-1983.a.tuna.free"])
    }

    @MainActor func testWarmUpSelectsReachablePublicEndpointWhenLocalFails() async throws {
        let log = TransportRecorder()
        let endpoints = Config.mergedEndpoints(
            bundledLocal: "http://192.168.0.103:8000",
            bundledPublic: "https://swift-walrus-1983.a.tuna.free"
        )
        let api = VoiceAPI(
            endpoints: { endpoints },
            token: String(repeating: "c", count: 32),
            transport: { request, _ in
                let url = try XCTUnwrap(request.url)
                log.record(url)
                if url.host == "192.168.0.103" {
                    throw URLError(.cannotConnectToHost)
                }
                let ok = Data(#"{"status":"ok","telegram":"connected"}"#.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
                return (ok, resp)
            }
        )

        await api.warmUp()
        let before = log.urls.count
        _ = try await api.health()
        let after = Array(log.urls.dropFirst(before))
        XCTAssertEqual(after.map(\.host), ["swift-walrus-1983.a.tuna.free"])
    }
}

private final class TransportRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ url: URL) {
        lock.lock()
        storage.append(url)
        lock.unlock()
    }
}

