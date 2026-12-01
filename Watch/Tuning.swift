import Foundation

enum CueMode: String, CaseIterable, Identifiable {
    case tone, phrase, both, none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tone: "Тон"
        case .phrase: "«Слушаю»"
        case .both: "Тон и голос"
        case .none: "Без звука"
        }
    }
}

struct Tuning {
    var cueToRecordDelay = 0.3
    var initialWait = 12.0
    var followUpWindow = 10.0
    var silenceTimeout = 2.5
    var minSpeech = 0.35
    var onset = 0.15
    var preRoll = 0.5
    var maxRecording = 60.0
    var maxSession = 360.0
    var processingTimeout = 180.0
    var hapticInterval = 2.5
    var ttsRate = 0.5
    var calibration = 0.5
    var marginDB = 12.0
    var floorDB = -50.0
    var hysteresisDB = 3.0
    var adaptation = 0.02
    var tail = 0.4
    var cueMode = CueMode.tone
    var processingSound = true
    var useHeadphones = true
    var autoStartOnLaunch = true
    var extendedRuntime = false

    static let useHeadphonesKey = "useHeadphones"

    struct Parameter: Identifiable {
        let key: String
        let title: String
        let range: ClosedRange<Double>
        let step: Double
        fileprivate let path: WritableKeyPath<Tuning, Double>
        var defaultValue: Double { Tuning()[keyPath: path] }
        var id: String { key }
    }

    static let parameters: [Parameter] = [
        .init(key: "cueToRecordDelay", title: "Пауза после сигнала, с", range: 0...2, step: 0.05, path: \.cueToRecordDelay),
        .init(key: "initialWait", title: "Ожидание речи, с", range: 1...30, step: 1, path: \.initialWait),
        .init(key: "followUpWindow", title: "Окно уточнения, с", range: 1...30, step: 1, path: \.followUpWindow),
        .init(key: "silenceTimeout", title: "Тишина до отправки, с", range: 0.25...5, step: 0.25, path: \.silenceTimeout),
        .init(key: "minSpeech", title: "Минимум речи, с", range: 0.1...1, step: 0.05, path: \.minSpeech),
        .init(key: "onset", title: "Длительность начала, с", range: 0.05...0.5, step: 0.05, path: \.onset),
        .init(key: "preRoll", title: "Предзапись, с", range: 0...2, step: 0.05, path: \.preRoll),
        .init(key: "maxRecording", title: "Предел записи, с", range: 2...60, step: 1, path: \.maxRecording),
        .init(key: "maxSession", title: "Предел сессии, с", range: 60...600, step: 15, path: \.maxSession),
        .init(key: "processingTimeout", title: "Ожидание ответа, с", range: 15...300, step: 5, path: \.processingTimeout),
        .init(key: "hapticInterval", title: "Интервал вибрации, с", range: 0.5...5, step: 0.5, path: \.hapticInterval),
        .init(key: "ttsRate", title: "Скорость голоса", range: 0.2...0.8, step: 0.05, path: \.ttsRate),
        .init(key: "calibration", title: "Калибровка фона, с", range: 0.1...1, step: 0.05, path: \.calibration),
        .init(key: "marginDB", title: "Запас над фоном, дБ", range: 3...24, step: 1, path: \.marginDB),
        .init(key: "floorDB", title: "Нижний порог, дБ", range: -65 ... -30, step: 1, path: \.floorDB),
        .init(key: "hysteresisDB", title: "Гистерезис, дБ", range: 1...10, step: 1, path: \.hysteresisDB),
        .init(key: "adaptation", title: "Адаптация фона", range: 0...0.2, step: 0.01, path: \.adaptation),
        .init(key: "tail", title: "Пауза после голоса, с", range: 0...2, step: 0.05, path: \.tail),
    ]

    init() {}

    init(defaults: UserDefaults) {
        self.init()
        for parameter in Self.parameters {
            if let number = defaults.object(forKey: parameter.key) as? NSNumber,
               number.doubleValue.isFinite {
                self[keyPath: parameter.path] = min(parameter.range.upperBound,
                                                    max(parameter.range.lowerBound, number.doubleValue))
            }
        }
        cueMode = defaults.string(forKey: "cueMode").flatMap(CueMode.init(rawValue:)) ?? .tone
        processingSound = (defaults.object(forKey: "processingSound") as? Bool) ?? true
        useHeadphones = (defaults.object(forKey: Self.useHeadphonesKey) as? Bool) ?? true
        autoStartOnLaunch = (defaults.object(forKey: "autoStartOnLaunch") as? Bool) ?? true
        extendedRuntime = (defaults.object(forKey: "extendedRuntime") as? Bool) ?? false
    }
}
