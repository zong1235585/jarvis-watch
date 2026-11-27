import SwiftUI

struct VoiceAppearance {
    let state: SessionState

    var title: String {
        switch state {
        case .idle: "Нажми и говори"
        case .cue: "Готовлюсь…"
        case .waitingSpeech: "Слушаю…"
        case .recording: "Записываю…"
        case .processing: "Думаю…"
        case .speaking: "Говорю…"
        case .ending: "Завершаю…"
        case .error: "Ошибка"
        }
    }

    var actionLabel: String? {
        switch state {
        case .idle: "Начать разговор"
        case .cue, .waitingSpeech: "Отменить ожидание"
        case .recording: "Отправить запись"
        case .processing: "Отменить запрос"
        case .speaking: "Остановить озвучку"
        case .ending, .error: nil
        }
    }

    var actionHint: String {
        switch state {
        case .idle: "Начинает голосовую сессию"
        case .recording: "Отправляет текущую запись на сервер"
        case .cue, .waitingSpeech, .processing, .speaking: "Завершает голосовую сессию"
        case .ending, .error: ""
        }
    }

    var tint: Color {
        switch state {
        case .idle: .blue
        case .cue, .waitingSpeech, .recording: .green
        case .processing: .orange
        case .speaking: .cyan
        case .ending: .gray
        case .error: .red
        }
    }

    var symbol: String {
        switch state {
        case .idle, .cue, .waitingSpeech: "mic.fill"
        case .recording: "arrow.up"
        case .processing, .speaking, .ending: "stop.fill"
        case .error: "exclamationmark"
        }
    }

    var animates: Bool {
        switch state {
        case .waitingSpeech, .processing, .speaking: true
        default: false
        }
    }
}

struct VoiceDial: View {
    let appearance: VoiceAppearance
    let level: Double
    let animates: Bool

    var body: some View {
        let running = animates && appearance.animates
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !running)) { context in
            let time = running ? context.date.timeIntervalSinceReferenceDate : 0
            ZStack {
                Circle().fill(appearance.tint.opacity(0.22)).padding(7)
                Circle().strokeBorder(appearance.tint.opacity(0.47), lineWidth: 2).padding(5)
                decoration(time: time)
                if appearance.state != .speaking || !animates {
                    Image(systemName: appearance.symbol)
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(appearance.tint)
                }
            }
        }
        .frame(width: 92, height: 92)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func decoration(time: TimeInterval) -> some View {
        switch appearance.state {
        case .waitingSpeech:
            let pulse = (sin(time * 4) + 1) / 2
            Circle()
                .strokeBorder(appearance.tint.opacity(0.3 + pulse * 0.5), lineWidth: 2)
                .padding(4 * (1 - pulse))
        case .recording:
            Circle()
                .trim(from: 0, to: max(0.025, min(level, 1)))
                .stroke(appearance.tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(3)
        case .processing:
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(appearance.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(time.truncatingRemainder(dividingBy: 1) * 360))
                .padding(3)
        case .speaking:
            if animates {
                HStack(spacing: 4) {
                    ForEach(0..<5) { bar in
                        let height = 10 + 21 * abs(sin(time * 7 + Double(bar) * 0.8))
                        Capsule().fill(appearance.tint).frame(width: 4, height: height)
                    }
                }
            }
        default:
            EmptyView()
        }
    }
}


