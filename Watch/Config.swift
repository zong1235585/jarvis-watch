import Foundation

@MainActor
enum Config {
    private struct DeviceConfig: Decodable {
        let baseURL: String
        let token: String
    }

    static var api: any VoiceAPIClient {
        if ProcessInfo.processInfo.arguments.contains("--mock-server") {
            return MockVoiceAPI()
        }
        if Secrets.baseURL.isEmpty, Secrets.token.isEmpty,
           let url = Bundle.main.url(forResource: "JarvisPrivate", withExtension: "plist"),
           let data = try? Data(contentsOf: url),
           let settings = try? PropertyListDecoder().decode(DeviceConfig.self, from: data) {
            return VoiceAPI(baseURL: settings.baseURL, token: settings.token) { WatchContext.shared.snapshot() }
        }
        return VoiceAPI(baseURL: Secrets.baseURL, token: Secrets.token) { WatchContext.shared.snapshot() }
    }
}
