import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct WatchMetric: Encodable {
    let value: Double
    let unit: String
    let measuredAt: Date
    var periodStart: Date? = nil

    enum CodingKeys: String, CodingKey {
        case value, unit
        case measuredAt = "measured_at"
        case periodStart = "period_start"
    }
}

struct WatchVoiceContext: Encodable {
    let timeZone: String
    let metrics: [String: WatchMetric]
    var calendar: WatchCalendar? = nil
    var location: WatchLocation? = nil
    var callFollowup: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case timeZone = "time_zone", metrics, calendar, location
        case callFollowup = "call_followup"
    }
}

struct WatchCalendar: Encodable {
    let from: Date
    let to: Date
    let events: [Event]
    let truncated: Bool

    struct Event: Encodable {
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool

        enum CodingKeys: String, CodingKey { case title, start, end, allDay = "all_day" }
    }
}

struct WatchLocation: Encodable {
    let latitude: Double
    let longitude: Double
    let measuredAt: Date

    init(latitude: Double, longitude: Double, measuredAt: Date) {
        self.latitude = (latitude * 10).rounded() / 10
        self.longitude = (longitude * 10).rounded() / 10
        self.measuredAt = measuredAt
    }

    enum CodingKeys: String, CodingKey { case latitude, longitude, measuredAt = "measured_at" }
}

struct VoiceMultipart {
    let boundary: String
    let data: Data

    init(audio: Data, sessionID: UUID, turn: Int, context: WatchVoiceContext? = nil,
         boundary: String = "Jarvis-\(UUID().uuidString)") {
        self.boundary = boundary
        var body = Data()

        func append(_ text: String) { body.append(contentsOf: text.utf8) }

        for (name, value) in [("session_id", sessionID.uuidString), ("turn", String(turn))] {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }

        if let context, !context.metrics.isEmpty || context.calendar != nil
            || context.location != nil || context.callFollowup == true {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let json = try? encoder.encode(context), json.count <= 4096 {
                append("--\(boundary)\r\n")
                append("Content-Disposition: form-data; name=\"context\"\r\n")
                append("Content-Type: application/json; charset=utf-8\r\n\r\n")
                body.append(json)
                append("\r\n")
            }
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"voice.m4a\"\r\n")
        append("Content-Type: audio/mp4\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")
        data = body
    }
}

final class VoiceAPI: VoiceAPIClient {
    private let baseURL: URL?
    private let token: String
    private let session: URLSession
    private let context: @MainActor () -> WatchVoiceContext?

    init(baseURL: String, token: String, context: @escaping @MainActor () -> WatchVoiceContext? = { nil }) {
        self.context = context
        let candidate = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
        if let candidate, candidate.scheme?.lowercased() == "https", candidate.host != nil,
           candidate.user == nil, candidate.password == nil, candidate.query == nil, candidate.fragment == nil {
            self.baseURL = candidate
        } else {
            self.baseURL = nil
        }
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)

        let configuration = URLSessionConfiguration.ephemeral
        #if canImport(Darwin)
        configuration.waitsForConnectivity = false
        #endif
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func upload(file: URL, sessionID: UUID, turn: Int) async throws -> VoiceReply {
        guard let baseURL, !token.isEmpty, !token.contains("\r"), !token.contains("\n") else {
            throw VoiceAPIError.notConfigured
        }
        try Task.checkCancellation()
        let audio = try Data(contentsOf: file)
        let multipart = VoiceMultipart(audio: audio, sessionID: sessionID, turn: turn, context: context())
        var request = URLRequest(url: baseURL.appendingPathComponent("voice"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
        request.setValue(sessionID.uuidString, forHTTPHeaderField: "X-Session-Id")
        request.setValue(String(turn), forHTTPHeaderField: "X-Turn")
        request.setValue("multipart/form-data; boundary=\(multipart.boundary)", forHTTPHeaderField: "Content-Type")

        do {
            #if os(Linux)
            request.httpBody = multipart.data
            let (data, response) = try await session.data(for: request)
            #else
            let (data, response) = try await session.upload(for: request, from: multipart.data)
            #endif
            return try decode(VoiceReply.self, data: data, response: response)
        } catch {
            throw translate(error)
        }
    }

    func speechAudio(text: String, rate: Float) async throws -> Data {
        guard let baseURL, !token.isEmpty, !token.contains("\r"), !token.contains("\n"),
              text.unicodeScalars.count <= 480 else { throw VoiceAPIError.notConfigured }
        var request = URLRequest(url: baseURL.appendingPathComponent("speech"))
        request.httpMethod = "POST"
        request.timeoutInterval = 7
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "rate": rate])
        let (audio, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.mimeType == "audio/mp4",
              !audio.isEmpty, audio.count <= 600_000 else { throw VoiceAPIError.invalidResponse }
        return audio
    }

    func health() async throws -> String {
        guard let baseURL else { throw VoiceAPIError.notConfigured }
        var request = URLRequest(url: baseURL.appendingPathComponent("health"))
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
        do {
            let (data, response) = try await session.data(for: request)
            let reply = try decode(HealthReply.self, data: data, response: response)
            guard reply.status == "ok", ["connected", "disconnected"].contains(reply.telegram) else {
                throw VoiceAPIError.invalidResponse
            }
            return reply.telegram == "connected" ? "Сервер на связи. Telegram подключён." : "Сервер на связи. Telegram отключён."
        } catch {
            throw translate(error)
        }
    }

    private func decode<Value: Decodable>(_ type: Value.Type, data: Data, response: URLResponse) throws -> Value {
        guard let response = response as? HTTPURLResponse else { throw VoiceAPIError.invalidResponse }
        switch response.statusCode {
        case 200: break
        case 401: throw VoiceAPIError.unauthorized
        default: throw VoiceAPIError.server
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw VoiceAPIError.invalidResponse
        }
    }

    private func translate(_ error: Error) -> Error {
        if Task.isCancelled || error is CancellationError { return CancellationError() }
        if let error = error as? URLError {
            if error.code == .cancelled { return CancellationError() }
            return error.code == .timedOut ? VoiceAPIError.timeout : VoiceAPIError.connection
        }
        return error as? VoiceAPIError ?? .connection
    }
}

// Do not resend voice recordings or credentials to a redirect target.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct MockVoiceAPI: VoiceAPIClient {
    init() {}

    func upload(file: URL, sessionID: UUID, turn: Int) async throws -> VoiceReply {
        try await Task.sleep(for: .seconds(1))
        if turn == 1 {
            return VoiceReply(
                status: "ok", transcript: "Тестовая фраза (мок)",
                speech: "Это тестовый ответ. Скажите уточнение.", listen: true,
                timings: VoiceTimings(stt_ms: 240, llm_ms: 760)
            )
        }
        return VoiceReply(status: "end", transcript: "Уточнение (мок)", speech: "Тестовая сессия завершена.")
    }

    func health() async throws -> String {
        "Тестовый сервер на связи"
    }
}



