import Foundation

struct DebugTimeline {
    struct Entry: Identifiable {
        let id: Int
        let name: String
        let elapsedMS: Int
        let stageMS: Int
    }

    private let origin: TimeInterval
    private(set) var entries: [Entry] = []
    var serverTimings: VoiceTimings?

    init(start: TimeInterval = 0) { origin = start }

    mutating func record(_ name: String, at time: TimeInterval) {
        let elapsed = max(0, Int(((time - origin) * 1000).rounded()))
        entries.append(Entry(id: entries.count, name: name, elapsedMS: elapsed,
                             stageMS: elapsed - (entries.last?.elapsedMS ?? 0)))
    }
}
