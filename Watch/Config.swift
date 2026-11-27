import Foundation

@MainActor
enum Config {
    static var api: any VoiceAPIClient {
        if ProcessInfo.processInfo.arguments.contains("--mock-server") {
            return MockVoiceAPI()
        }
        return VoiceAPI(baseURL: Secrets.baseURL, token: Secrets.token)
    }
}
