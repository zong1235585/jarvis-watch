import AppIntents
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry { let date: Date }

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

struct WidgetFace: View {
    @Environment(\.widgetFamily) private var family
    var body: some View {
        Group {
            if family == .accessoryCircular {
                ZStack { AccessoryWidgetBackground(); Image(systemName: "mic.fill") }
                    .accessibilityLabel("Начать разговор с Джарвисом")
            } else {
                Button(intent: StartJarvisIntent()) {
                    Label("Спросить Джарвиса", systemImage: "mic.fill")
                }
                .handGestureShortcut(.primaryAction)
            }
        }
        .widgetURL(URL(string: "jarvis-watch://listen"))
        .containerBackground(for: .widget) { Color.clear }
    }
}

@main
struct JarvisWidgetBundle: WidgetBundle {
    var body: some Widget {
        JarvisWidget()
        JarvisVoiceControl()
    }
}

struct JarvisWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "JarvisVoice", provider: Provider()) { _ in WidgetFace() }
            .configurationDisplayName("Джарвис")
            .description("Открыть голосовой разговор.")
            .supportedFamilies([.accessoryRectangular, .accessoryCircular])
    }
}

struct JarvisVoiceControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "JarvisVoiceControl") {
            ControlWidgetButton(action: StartJarvisIntent()) {
                Label("Спросить Джарвиса", systemImage: "mic.fill")
            }
        }
        .displayName("Джарвис")
        .description("Начать голосовой разговор.")
    }
}
