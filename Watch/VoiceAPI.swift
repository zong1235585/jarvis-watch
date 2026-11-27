import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct VoiceMultipart {
    let boundary: String
    let data: Data

    init(audio: Data, sessionID: UUID, turn: Int, boundary: String = "Jarvis-\(UUID().uuidString)") {
        self.boundary = boundary
        var body = Data()

        func append(_ text: String) { body.append(contentsOf: text.utf8) }

        for (name, value) in [("session_id", sessionID.uuidString), ("turn", String(turn))] {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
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

    init(baseURL: String, token: String) {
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
        let multipart = VoiceMultipart(audio: audio, sessionID: sessionID, turn: turn)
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



