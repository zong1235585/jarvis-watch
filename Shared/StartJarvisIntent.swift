import AppIntents
import Combine

// An intent that opens its app runs in the application process. Keep a pending
// request until its scene becomes active, including during a cold launch.
@MainActor final class LaunchRequests: ObservableObject {
    static let shared = LaunchRequests()
    @Published private(set) var pending = false
    func request() { pending = true }
    func consume() { pending = false }
}

enum JarvisDestination: String, AppEnum {
    case conversation

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Экран"
    static let caseDisplayRepresentations: [JarvisDestination: DisplayRepresentation] = [
        .conversation: "Разговор"
    ]
}

struct StartJarvisIntent: OpenIntent {
    static var title: LocalizedStringResource = "Начать разговор"
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Экран", default: .conversation)
    var target: JarvisDestination

    @MainActor func perform() async throws -> some IntentResult {
        LaunchRequests.shared.request()
        return .result()
    }
}
