import Foundation

struct VoiceTimings: Decodable, Equatable, Sendable {
    var stt_ms = 0
    var llm_ms = 0
    private enum CodingKeys: String, CodingKey { case stt_ms, llm_ms }

    init(stt_ms: Int = 0, llm_ms: Int = 0) {
        self.stt_ms = stt_ms
        self.llm_ms = llm_ms
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stt_ms = try values.decodeIfPresent(Int.self, forKey: .stt_ms) ?? 0
        llm_ms = try values.decodeIfPresent(Int.self, forKey: .llm_ms) ?? 0
    }
}

struct ClientAction: Decodable, Equatable, Sendable {
    var type = ""
    var target = ""

    private enum CodingKeys: String, CodingKey { case type, target }

    init(type: String = "", target: String = "") {
        self.type = type
        self.target = target
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decodeIfPresent(String.self, forKey: .type) ?? ""
        target = try values.decodeIfPresent(String.self, forKey: .target) ?? ""
    }
}

struct VoiceReply: Decodable, Equatable, Sendable {
    var status = ""
    var transcript = ""
    var speech = ""
    var listen = false
    var timings = VoiceTimings()
    var action: ClientAction? = nil
    var job_id: String? = nil
    var progress: String? = nil
    var seq: Int? = nil
    var audio_b64: String? = nil
    var audio_chunks: [String]? = nil

    private enum CodingKeys: String, CodingKey {
        case status, transcript, speech, listen, timings, action, job_id, progress, seq, audio_b64, audio_chunks
    }

    init(status: String, transcript: String = "", speech: String = "", listen: Bool = false,
         timings: VoiceTimings = .init(), action: ClientAction? = nil,
         job_id: String? = nil, progress: String? = nil,
         seq: Int? = nil, audio_b64: String? = nil, audio_chunks: [String]? = nil) {
        self.status = status
        self.transcript = transcript
        self.speech = speech
        self.listen = listen
        self.timings = timings
        self.action = action
        self.job_id = job_id
        self.progress = progress
        self.seq = seq
        self.audio_b64 = audio_b64
        self.audio_chunks = audio_chunks
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        status = try values.decodeIfPresent(String.self, forKey: .status) ?? ""
        transcript = try values.decodeIfPresent(String.self, forKey: .transcript) ?? ""
        speech = try values.decodeIfPresent(String.self, forKey: .speech) ?? ""
        listen = try values.decodeIfPresent(Bool.self, forKey: .listen) ?? false
        timings = try values.decodeIfPresent(VoiceTimings.self, forKey: .timings) ?? .init()
        action = try values.decodeIfPresent(ClientAction.self, forKey: .action)
        job_id = try values.decodeIfPresent(String.self, forKey: .job_id)
        progress = try values.decodeIfPresent(String.self, forKey: .progress)
        seq = try values.decodeIfPresent(Int.self, forKey: .seq)
        audio_b64 = try values.decodeIfPresent(String.self, forKey: .audio_b64)
        audio_chunks = try values.decodeIfPresent([String].self, forKey: .audio_chunks)
    }
}

struct HealthReply: Decodable {
    let status: String
    let telegram: String
}

enum VoiceAPIError: LocalizedError {
    case notConfigured, unauthorized, timeout, connection, temporaryServer, invalidResponse, server
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Проверь настройки сервера"
        case .unauthorized: return "Неверный токен"
        case .timeout: return "Сервер не ответил"
        case .connection, .temporaryServer: return "Нет связи с сервером"
        case .invalidResponse, .server: return "Что-то пошло не так"
        }
    }
}
