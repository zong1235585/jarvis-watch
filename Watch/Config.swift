import Foundation

@MainActor
enum Config {
    static let overrideURLKey = "serverOverrideURL"
    static let localURLKey = "serverLocalURL"

    private struct DeviceConfig: Decodable {
        let baseURL: String
        let token: String
    }

    private static var privateSettings: DeviceConfig? {
        if let url = Bundle.main.url(forResource: "JarvisPrivate", withExtension: "plist"),
           let data = try? Data(contentsOf: url),
           let settings = try? PropertyListDecoder().decode(DeviceConfig.self, from: data) {
            return settings
        }
        return nil
    }

    static func serverEndpoints() -> [URL] {
        var list: [URL] = []
        let defaults = UserDefaults.standard
        let localRaw = defaults.string(forKey: localURLKey) ?? ""
        if let local = VoiceAPI.validatedServerURL(localRaw) {
            list.append(local)
        }
        let overrideRaw = defaults.string(forKey: overrideURLKey) ?? ""
        if let override = VoiceAPI.validatedServerURL(overrideRaw), !list.contains(override) {
            list.append(override)
        }
        let bundledRaw = !Secrets.baseURL.isEmpty ? Secrets.baseURL : (privateSettings?.baseURL ?? "")
        if let bundled = VoiceAPI.validatedServerURL(bundledRaw), !list.contains(bundled) {
            list.append(bundled)
        }
        return list
    }

    static var bundledBaseURL: String {
        !Secrets.baseURL.isEmpty ? Secrets.baseURL : (privateSettings?.baseURL ?? "")
    }

    static var api: any VoiceAPIClient {
        if ProcessInfo.processInfo.arguments.contains("--mock-server") {
            return MockVoiceAPI()
        }
        let token = (!Secrets.baseURL.isEmpty || !Secrets.token.isEmpty)
            ? Secrets.token
            : (privateSettings?.token ?? "")
        return VoiceAPI(endpoints: { serverEndpoints() }, token: token) { WatchContext.shared.snapshot() }
    }
}
