import AppIntents
import SwiftUI

@main @MainActor
struct JarvisApp: App {
    @StateObject private var controller: SessionController

    init() {
        let audio = AudioCapture()
        let runtime = RuntimeSupport()
        let api = Config.api
        let session = SessionController(
            audio: audio,
            speaker: Speaker(api: api) { audio.isEngineRunning },
            cues: audio.cuePlayer,
            api: api,
            onSessionActive: { active in
                WatchContext.shared.sessionChanged(active: active)
                if active {
                    if Tuning(defaults: .standard).extendedRuntime { runtime.start() }
                } else {
                    runtime.stop()
                }
            },
            onCallFollowup: { WatchContext.shared.setCallFollowup($0) }
        )
        runtime.onExpiration = { [weak session] in session?.interrupt() }
        _controller = StateObject(wrappedValue: session)
        JarvisShortcuts.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup { ContentView(controller: controller, launch: .shared) }
    }
}

struct JarvisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartJarvisIntent(),
                    phrases: [
                        "\(.applicationName)",
                        "Начать разговор с \(.applicationName)",
                        "Начни разговор с \(.applicationName)",
                        "Привет \(.applicationName)",
                        "Эй \(.applicationName)",
                        "Слушай \(.applicationName)",
                        "Запусти \(.applicationName)",
                        "Включи \(.applicationName)",
                        "Спроси \(.applicationName)",
                        "Поговорить с \(.applicationName)",
                    ],
                    shortTitle: "Начать разговор", systemImageName: "mic.fill")
    }
}
