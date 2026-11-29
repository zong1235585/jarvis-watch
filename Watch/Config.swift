import Foundation

@MainActor
enum Config {
    static let overrideURLKey = "serverOverrideURL"
    static let localURLKey = "serverLocalURL"

    private struct DeviceConfig: Decodable {
        let baseURL: String
        let token: String
        let localBaseURL: String?
    }

    private static var privateSettings: DeviceConfig? {
        if let url = Bundle.main.url(forResource: "JarvisPrivate", withExtension: "plist"),
           let data = try? Data(contentsOf: url),
           let settings = try? PropertyListDecoder().decode(DeviceConfig.self, from: data) {
            return settings
        }
        return nil
    }

    nonisolated static func mergedEndpoints(
        localOverride: String = "",
        httpsOverride: String = "",
        bundledLocal: String = "",
        bundledPublic: String = ""
    ) -> [URL] {
        var list: [URL] = []
        let trimmedLocal = localOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let localCandidate = trimmedLocal.isEmpty ? bundledLocal : trimmedLocal
        for raw in [localCandidate, httpsOverride, bundledPublic] {
            if let url = VoiceAPI.validatedServerURL(raw), !list.contains(url) {
                list.append(url)
            }
        }
        return list
    }

    static var bundledLocalURL: String {
        Secrets.baseURL.isEmpty ? (privateSettings?.localBaseURL ?? "") : ""
    }

    static func serverEndpoints() -> [URL] {
        let defaults = UserDefaults.standard
        return mergedEndpoints(
            localOverride: defaults.string(forKey: localURLKey) ?? "",
            httpsOverride: defaults.string(forKey: overrideURLKey) ?? "",
            bundledLocal: Secrets.baseURL.isEmpty ? (privateSettings?.localBaseURL ?? "") : "",
            bundledPublic: !Secrets.baseURL.isEmpty ? Secrets.baseURL : (privateSettings?.baseURL ?? "")
        )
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
