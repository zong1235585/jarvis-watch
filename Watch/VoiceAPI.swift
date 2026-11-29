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

struct WatchDeviceInfo: Encodable, Sendable {
    var batteryState: String? = nil
    var lowPowerMode: Bool? = nil
    var thermalState: String? = nil
    var watchOSVersion: String? = nil
    var model: String? = nil

    enum CodingKeys: String, CodingKey {
        case batteryState = "battery_state"
        case lowPowerMode = "low_power_mode"
        case thermalState = "thermal_state"
        case watchOSVersion = "watchos_version"
        case model
    }
}

struct WatchSleepSummary: Encodable, Sendable {
    let totalMinutes: Int
    let deepMinutes: Int
    let remMinutes: Int
    let coreMinutes: Int
    let awakeMinutes: Int

    enum CodingKeys: String, CodingKey {
        case totalMinutes = "total_minutes"
        case deepMinutes = "deep_minutes"
        case remMinutes = "rem_minutes"
        case coreMinutes = "core_minutes"
        case awakeMinutes = "awake_minutes"
    }
}

struct WatchWorkoutSummary: Encodable, Sendable {
    let activity: String
    let durationMinutes: Int
    var energyKcal: Double? = nil
    var distanceKm: Double? = nil

    enum CodingKeys: String, CodingKey {
        case activity
        case durationMinutes = "duration_minutes"
        case energyKcal = "energy_kcal"
        case distanceKm = "distance_km"
    }
}

struct WatchMotionSummary: Encodable, Sendable {
    let state: String
    var confidence: String? = nil
}

struct WatchReminder: Encodable, Sendable {
    let title: String
    var due: Date? = nil
    var list: String? = nil
    var priority: Int? = nil
}

struct WatchVoiceContext: Encodable {
    let timeZone: String
    let metrics: [String: WatchMetric]
    var calendar: WatchCalendar? = nil
    var location: WatchLocation? = nil
    var callFollowup: Bool? = nil
    var device: WatchDeviceInfo? = nil
    var sleep: WatchSleepSummary? = nil
    var workout: WatchWorkoutSummary? = nil
    var motion: WatchMotionSummary? = nil
    var reminders: [WatchReminder]? = nil

    var hasPayload: Bool {
        !metrics.isEmpty || calendar != nil || location != nil || callFollowup == true
            || device != nil || sleep != nil || workout != nil || motion != nil
            || (reminders.map { !$0.isEmpty } ?? false)
    }

    enum CodingKeys: String, CodingKey {
        case timeZone = "time_zone", metrics, calendar, location
        case callFollowup = "call_followup", device, sleep, workout, motion, reminders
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
    var exact: Bool? = nil
    var altitudeM: Double? = nil
    var speedMps: Double? = nil
    var accuracyM: Double? = nil
    var locality: String? = nil

    init(latitude: Double, longitude: Double, measuredAt: Date, exact: Bool = false,
         altitudeM: Double? = nil, speedMps: Double? = nil, accuracyM: Double? = nil, locality: String? = nil) {
        if exact {
            self.latitude = (latitude * 100_000).rounded() / 100_000
            self.longitude = (longitude * 100_000).rounded() / 100_000
            self.exact = true
        } else {
            self.latitude = (latitude * 10).rounded() / 10
            self.longitude = (longitude * 10).rounded() / 10
            self.exact = nil
        }
        self.measuredAt = measuredAt
        self.altitudeM = altitudeM.map { ($0 * 10).rounded() / 10 }
        self.speedMps = speedMps.map { ($0 * 10).rounded() / 10 }
        self.accuracyM = accuracyM.map { $0.rounded() }
        self.locality = locality
    }

    enum CodingKeys: String, CodingKey {
        case latitude, longitude, measuredAt = "measured_at", exact
        case altitudeM = "altitude_m", speedMps = "speed_mps", accuracyM = "accuracy_m", locality
    }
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

        if let context, context.hasPayload {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let json = try? encoder.encode(context), json.count <= 32_768 {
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

@MainActor
final class VoiceAPI: VoiceAPIClient {
    typealias Transport = @Sendable (URLRequest, Data?) async throws -> (Data, URLResponse)

    private let endpointsProvider: @MainActor () -> [URL]
    private let token: String
    private let session: URLSession
    private let transport: Transport
    private let context: @MainActor () -> WatchVoiceContext?
    private var preferredURL: URL?
    private var preferredURLExpiresAt: Date = .distantPast
    private var localReachabilityCache: [URL: (reachable: Bool, expiresAt: Date)] = [:]

    convenience init(baseURL: String, token: String, context: @escaping @MainActor () -> WatchVoiceContext? = { nil }) {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = Self.validatedServerURL(trimmed)
        self.init(endpoints: { parsed.map { [$0] } ?? [] }, token: token, context: context)
    }

    init(endpoints: @escaping @MainActor () -> [URL], token: String,
         session: URLSession? = nil,
         transport: Transport? = nil,
         context: @escaping @MainActor () -> WatchVoiceContext? = { nil }) {
        self.endpointsProvider = endpoints
        self.context = context
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)

        let activeSession: URLSession
        if let session {
            activeSession = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            #if canImport(Darwin)
            configuration.waitsForConnectivity = false
            #endif
            configuration.timeoutIntervalForRequest = 45
            configuration.timeoutIntervalForResource = 240
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            activeSession = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        }
        self.session = activeSession
        self.transport = transport ?? { request, uploadData in
            if let uploadData {
                #if os(Linux)
                var req = request
                req.httpBody = uploadData
                return try await activeSession.data(for: req)
                #else
                return try await activeSession.upload(for: request, from: uploadData)
                #endif
            }
            return try await activeSession.data(for: request)
        }
    }

    nonisolated static func validatedServerURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let candidate = URL(string: trimmed),
              let scheme = candidate.scheme?.lowercased(), let host = candidate.host?.lowercased(),
              candidate.user == nil, candidate.password == nil, candidate.query == nil, candidate.fragment == nil else {
            return nil
        }
        if scheme == "https" { return candidate }
        if scheme == "http" && isLocalNetworkHost(host) { return candidate }
        return nil
    }

    nonisolated static func isLocalNetworkHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".local") { return true }
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") { return true }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) { return true }
        }
        return false
    }

    private func orderedEndpoints() throws -> [URL] {
        let list = endpointsProvider()
        guard !list.isEmpty else { throw VoiceAPIError.notConfigured }
        if let preferredURL, preferredURLExpiresAt > Date(), let idx = list.firstIndex(of: preferredURL), idx > 0 {
            var reordered = [list[idx]]
            reordered.append(contentsOf: list.enumerated().filter { $0.offset != idx }.map(\.element))
            return reordered
        }
        return list
    }

    private func probeLocalIfNeeded(_ baseURL: URL, hasFallback: Bool) async -> Bool {
        guard hasFallback, let host = baseURL.host?.lowercased(), Self.isLocalNetworkHost(host) else {
            return true
        }
        let now = Date()
        if let cached = localReachabilityCache[baseURL], cached.expiresAt > now {
            return cached.reachable
        }
        var probe = URLRequest(url: baseURL.appendingPathComponent("health"))
        probe.httpMethod = "GET"
        probe.timeoutInterval = 1.8
        do {
            let (_, response) = try await transport(probe, nil)
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            localReachabilityCache[baseURL] = (ok, Date().addingTimeInterval(ok ? 15 : 5))
            return ok
        } catch {
            localReachabilityCache[baseURL] = (false, Date().addingTimeInterval(5))
            return false
        }
    }

    private func withFallback<Value>(
        probeLocalFirst: Bool = false,
        _ operation: @MainActor (URL) async throws -> Value
    ) async throws -> Value {
        let candidates = try orderedEndpoints()
        var lastError: Error = VoiceAPIError.connection
        for (index, baseURL) in candidates.enumerated() {
            try Task.checkCancellation()
            let hasMore = index < candidates.count - 1
            if probeLocalFirst, !(await probeLocalIfNeeded(baseURL, hasFallback: hasMore)) {
                lastError = VoiceAPIError.connection
                if preferredURL == baseURL {
                    preferredURL = nil
                    preferredURLExpiresAt = .distantPast
                }
                continue
            }
            do {
                let value = try await operation(baseURL)
                preferredURL = baseURL
                preferredURLExpiresAt = Date().addingTimeInterval(30)
                if let host = baseURL.host?.lowercased(), Self.isLocalNetworkHost(host) {
                    localReachabilityCache[baseURL] = (true, Date().addingTimeInterval(15))
                }
                return value
            } catch let error as VoiceAPIError {
                lastError = error
                if let host = baseURL.host?.lowercased(), Self.isLocalNetworkHost(host) {
                    localReachabilityCache[baseURL] = (false, Date().addingTimeInterval(5))
                }
                if preferredURL == baseURL {
                    preferredURL = nil
                    preferredURLExpiresAt = .distantPast
                }
                if case .unauthorized = error { throw error }
                if case .notConfigured = error { throw error }
                if case .invalidResponse = error { throw error }
            } catch {
                if error is CancellationError { throw error }
                if let host = baseURL.host?.lowercased(), Self.isLocalNetworkHost(host) {
                    localReachabilityCache[baseURL] = (false, Date().addingTimeInterval(5))
                }
                if preferredURL == baseURL {
                    preferredURL = nil
                    preferredURLExpiresAt = .distantPast
                }
                lastError = error
            }
        }
        throw lastError
    }

    func upload(file: URL, sessionID: UUID, turn: Int) async throws -> VoiceReply {
        try await upload(file: file, sessionID: sessionID, turn: turn, mode: .normal, ttsRate: Float(Tuning().ttsRate))
    }

    func upload(file: URL, sessionID: UUID, turn: Int, mode: VoiceCaptureMode, ttsRate: Float) async throws -> VoiceReply {
        guard !token.isEmpty, !token.contains("\r"), !token.contains("\n") else {
            throw VoiceAPIError.notConfigured
        }
        try Task.checkCancellation()
        let audio = try Data(contentsOf: file)
        let multipart = VoiceMultipart(audio: audio, sessionID: sessionID, turn: turn, context: context())
        return try await withFallback(probeLocalFirst: true) { baseURL in
            var request = URLRequest(url: baseURL.appendingPathComponent("voice"))
            request.httpMethod = "POST"
            let host = baseURL.host?.lowercased() ?? ""
            request.timeoutInterval = Self.isLocalNetworkHost(host) ? 8 : 45
            request.setValue("Bearer \(self.token)", forHTTPHeaderField: "Authorization")
            request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
            request.setValue("1", forHTTPHeaderField: "X-Async-Jobs")
            request.setValue("1", forHTTPHeaderField: "X-Inline-Audio")
            request.setValue(String(format: "%.2f", ttsRate), forHTTPHeaderField: "X-TTS-Rate")
            if mode == .dictation {
                request.setValue("dictation", forHTTPHeaderField: "X-Voice-Mode")
            }
            request.setValue(sessionID.uuidString, forHTTPHeaderField: "X-Session-Id")
            request.setValue(String(turn), forHTTPHeaderField: "X-Turn")
            request.setValue("multipart/form-data; boundary=\(multipart.boundary)", forHTTPHeaderField: "Content-Type")
            do {
                let (data, response) = try await self.transport(request, multipart.data)
                return try self.decode(VoiceReply.self, data: data, response: response)
            } catch {
                throw self.translate(error)
            }
        }
    }

    func pollJob(id: String) async throws -> VoiceReply {
        try await pollJob(id: id, afterSeq: 0, waitSeconds: 0)
    }

    func pollJob(id: String, afterSeq: Int, waitSeconds: Double) async throws -> VoiceReply {
        guard !token.isEmpty else { throw VoiceAPIError.notConfigured }
        return try await withFallback(probeLocalFirst: true) { baseURL in
            let url: URL
            if waitSeconds > 0,
               var comps = URLComponents(url: baseURL.appendingPathComponent("voice/jobs/\(id)"), resolvingAgainstBaseURL: false) {
                comps.queryItems = [
                    URLQueryItem(name: "wait", value: String(Int(min(max(waitSeconds, 1), 20)))),
                    URLQueryItem(name: "after", value: String(max(0, afterSeq))),
                ]
                url = comps.url ?? baseURL.appendingPathComponent("voice/jobs/\(id)")
            } else {
                url = baseURL.appendingPathComponent("voice/jobs/\(id)")
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = max(12, waitSeconds + 8)
            request.setValue("Bearer \(self.token)", forHTTPHeaderField: "Authorization")
            request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
            do {
                let (data, response) = try await self.transport(request, nil)
                return try self.decode(VoiceReply.self, data: data, response: response)
            } catch {
                throw self.translate(error)
            }
        }
    }

    func cancelJob(id: String) async {
        guard !token.isEmpty else { return }
        _ = try? await withFallback(probeLocalFirst: true) { baseURL in
            var request = URLRequest(url: baseURL.appendingPathComponent("voice/jobs/\(id)"))
            request.httpMethod = "DELETE"
            request.timeoutInterval = 5
            request.setValue("Bearer \(self.token)", forHTTPHeaderField: "Authorization")
            request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
            let (_, response) = try await self.transport(request, nil)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 404 else {
                throw VoiceAPIError.connection
            }
            return true
        }
    }

    func speechAudio(text: String, rate: Float) async throws -> Data {
        guard !token.isEmpty, !token.contains("\r"), !token.contains("\n"),
              text.unicodeScalars.count <= 480 else { throw VoiceAPIError.notConfigured }
        let bodyData = try JSONSerialization.data(withJSONObject: ["text": text, "rate": rate])
        return try await withFallback(probeLocalFirst: true) { baseURL in
            var request = URLRequest(url: baseURL.appendingPathComponent("speech"))
            request.httpMethod = "POST"
            request.timeoutInterval = 18
            request.setValue("Bearer \(self.token)", forHTTPHeaderField: "Authorization")
            request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
            do {
                let (audio, response) = try await self.transport(request, nil)
                guard let http = response as? HTTPURLResponse else {
                    throw VoiceAPIError.invalidResponse
                }
                guard http.statusCode == 200 else {
                    throw http.statusCode == 401 ? VoiceAPIError.unauthorized : VoiceAPIError.server
                }
                guard let mime = http.mimeType?.lowercased(), ["audio/mp4", "audio/m4a"].contains(mime),
                      !audio.isEmpty, audio.count <= 900_000 else {
                    throw VoiceAPIError.invalidResponse
                }
                return audio
            } catch {
                throw self.translate(error)
            }
        }
    }

    func health() async throws -> String {
        try await withFallback { baseURL in
            var request = URLRequest(url: baseURL.appendingPathComponent("health"))
            request.httpMethod = "GET"
            let host = baseURL.host?.lowercased() ?? ""
            request.timeoutInterval = Self.isLocalNetworkHost(host) ? 3 : 8
            request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
            do {
                let (data, response) = try await self.transport(request, nil)
                let reply = try self.decode(HealthReply.self, data: data, response: response)
                guard reply.status == "ok", ["connected", "disconnected"].contains(reply.telegram) else {
                    throw VoiceAPIError.invalidResponse
                }
                let kind = Self.isLocalNetworkHost(host) ? "Wi-Fi" : "Сеть"
                return reply.telegram == "connected"
                    ? "Сервер на связи (\(kind)). Telegram подключён."
                    : "Сервер на связи (\(kind)). Telegram отключён."
            } catch {
                throw self.translate(error)
            }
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



