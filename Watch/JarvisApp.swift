import AppIntents
import SwiftUI

@main @MainActor
struct JarvisApp: App {
    @StateObject private var controller: SessionController

    init() {
        let audio = AudioCapture()
        let runtime = RuntimeSupport()
        let session = SessionController(audio: audio, speaker: Speaker(engine: audio.engine),
                                       cues: audio.cuePlayer, api: Config.api) { active in
            if active {
                if Tuning(defaults: .standard).extendedRuntime { runtime.start() }
            } else {
                runtime.stop()
            }
        }
        runtime.onExpiration = { [weak session] in session?.interrupt() }
        _controller = StateObject(wrappedValue: session)
    }

    var body: some Scene {
        WindowGroup { ContentView(controller: controller, launch: .shared) }
    }
}

struct JarvisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartJarvisIntent(),
                    phrases: ["\(.applicationName)", "Начать разговор с \(.applicationName)"],
                    shortTitle: "Начать разговор", systemImageName: "mic.fill")
    }
}
