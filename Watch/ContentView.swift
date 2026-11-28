import SwiftUI

struct ForegroundLaunch {
    private var waitingForForeground = true

    mutating func shouldStart(phase: ScenePhase, requested: Bool, autoStart: Bool) -> Bool {
        switch phase {
        case .background:
            waitingForForeground = true
            return false
        case .active:
            let enteringForeground = waitingForForeground
            waitingForForeground = false
            return requested || (enteringForeground && autoStart)
        default:
            // A permission sheet or a dimmed display can briefly make the scene inactive.
            return false
        }
    }
}

@MainActor
struct ContentView: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var launch: LaunchRequests
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var page = 0
    @State private var foregroundLaunch = ForegroundLaunch()

    private var appearance: VoiceAppearance { VoiceAppearance(state: controller.state) }
    private var tuning: Tuning { Tuning(defaults: .standard) }

    var body: some View {
        Group {
            if dimmed {
                Text(appearance.title).font(.caption2).foregroundStyle(.secondary)
            } else {
                TabView(selection: $page) {
                    conversation.tag(0)
                    SettingsPage(controller: controller).tag(1)
                    debugPage.tag(2)
                }
                .tabViewStyle(.page)
            }
        }
        .onAppear {
            let open = openURL
            controller.setURLOpener { url in
                open(url)
                return true
            }
        }
        .onChange(of: phase, initial: true) { _, _ in activate() }
        .onChange(of: launch.pending) { _, _ in activate() }
        .onOpenURL { url in
            if url.scheme == "jarvis-watch", url.host == "listen" { launch.request() }
        }
    }

    private func activate() {
        let settings = tuning
        let environment = ProcessInfo.processInfo.environment
        let autoStart = settings.autoStartOnLaunch && environment["JARVIS_DISABLE_AUTOSTART"] != "1"
            && environment["XCTestConfigurationFilePath"] == nil
        guard foregroundLaunch.shouldStart(phase: phase, requested: launch.pending, autoStart: autoStart) else { return }
        if launch.pending { launch.consume() }
        page = 0
        controller.start(tuning: settings)
    }

    private var conversation: some View {
        VStack(spacing: 4) {
            Button { controller.tap(tuning: tuning) } label: {
                VoiceDial(appearance: appearance, level: controller.level,
                          animates: !reduceMotion && phase == .active && page == 0)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(appearance.actionLabel == nil)
            .handGestureShortcut(.primaryAction, isEnabled: page == 0 && appearance.actionLabel != nil)
            .accessibilityLabel(appearance.actionLabel ?? appearance.title)
            .accessibilityHint(appearance.actionHint)
            Text(appearance.title).font(.headline).minimumScaleFactor(0.75)
            if controller.state == .idle {
                Button {
                    controller.startDictation(tuning: tuning)
                } label: {
                    Label("Быстрая заметка", systemImage: "note.text.badge.plus")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else if controller.captureMode == .dictation {
                Text("Режим заметки в Obsidian")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if controller.state == .processing, !controller.progressMessage.isEmpty {
                Text(controller.progressMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            if !controller.transcript.isEmpty || !controller.speech.isEmpty || !controller.lastError.isEmpty {
                ScrollView {
                    VStack(spacing: 3) {
                        if !controller.transcript.isEmpty {
                            Text("Я услышал: \(controller.transcript)").foregroundStyle(.secondary)
                        }
                        if !controller.speech.isEmpty { Text(controller.speech) }
                        if !controller.lastError.isEmpty && controller.lastError != controller.speech {
                            Text(controller.lastError).foregroundStyle(.red)
                        }
                    }.font(.footnote)
                }
            }
        }
        .padding(.horizontal, 3)
    }

    private var debugPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                Text("Хронология").font(.headline)
                if controller.timeline.entries.isEmpty { Text("Сессий ещё не было") }
                ForEach(controller.timeline.entries) { entry in
                    VStack(alignment: .leading) {
                        Text(verbatim: entry.name)
                        Text("\(entry.elapsedMS) мс · +\(entry.stageMS) мс")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if let t = controller.timeline.serverTimings {
                    Text("STT \(t.stt_ms) мс · Агент \(t.llm_ms) мс")
                }
                if !controller.lastError.isEmpty { Text(controller.lastError).foregroundStyle(.red) }
            }
            .font(.caption2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom)
        }
    }
}

@MainActor
private struct SettingsPage: View {
    @ObservedObject var controller: SessionController
    @AppStorage("cueMode") private var mode = "tone"
    @AppStorage("processingSound") private var processingSound = true
    @AppStorage(RussianVoices.defaultsKey) private var voice = RussianVoices.ruslan
    @AppStorage("autoStartOnLaunch") private var autoStart = true
    @AppStorage("extendedRuntime") private var extended = false
    @AppStorage(Config.localURLKey) private var localURL = ""
    @AppStorage(Config.overrideURLKey) private var overrideURL = ""
    @State private var checking = false
    @State private var testing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text("Настройки").font(.headline)
                Toggle("Старт при открытии", isOn: $autoStart)
                Picker("Сигнал старта", selection: $mode) {
                    Text("Тон").tag("tone")
                    Text("«Слушаю»").tag("phrase")
                    Text("Тон и голос").tag("both")
                    Text("Без звука").tag("none")
                }
                Toggle("Звук ожидания", isOn: $processingSound)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Сервер и связь (без VPN)").font(.footnote).foregroundStyle(.secondary)
                    TextField("Wi-Fi ПК: http://192.168.0.x:8000", text: $localURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption2)
                    TextField("Tuna/HTTPS (опц.)", text: $overrideURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption2)
                    if !localURL.isEmpty || !overrideURL.isEmpty {
                        Button("Сбросить свои адреса") {
                            localURL = ""
                            overrideURL = ""
                        }.font(.caption2)
                    }
                    Button("Проверить связь") {
                        checking = true
                        Task { await controller.checkHealth(); checking = false }
                    }.disabled(checking)
                    if !controller.healthStatus.isEmpty {
                        Text(controller.healthStatus).font(.footnote)
                    }
                }
                ContextSettings()
                Picker("Голос ответа", selection: $voice) {
                    Text("Руслан · с ПК").tag(RussianVoices.ruslan)
                    ForEach(RussianVoices.installed, id: \.identifier) { item in
                        Text(RussianVoices.label(item)).tag(item.identifier)
                    }
                }
                Button("Тестовая озвучка") {
                    testing = true
                    Task { await controller.testSpeech(tuning: Tuning(defaults: .standard)); testing = false }
                }.disabled(testing || controller.state != .idle)
                ForEach(Tuning.parameters) { parameter in
                    NumericSetting(parameter: parameter)
                }
                Toggle("Продлённая сессия", isOn: $extended)
                    .disabled(!RuntimeSupport.configured)
                if !RuntimeSupport.configured {
                    Text("watchOS ограничивает продлённые сессии специальными категориями приложений.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Text("Версия 1.4.0 (6) · Claude Code")
                    .font(.caption2).foregroundStyle(.secondary)
            }.padding(.bottom)
        }
    }
}

@MainActor
private struct ContextSettings: View {
    @AppStorage(WatchContext.healthKey) private var healthEnabled = false
    @AppStorage(WatchContext.batteryKey) private var batteryEnabled = true
    @AppStorage(WatchContext.calendarKey) private var calendarEnabled = false
    @AppStorage(WatchContext.remindersKey) private var remindersEnabled = false
    @AppStorage(WatchContext.locationKey) private var locationEnabled = false
    @AppStorage(WatchContext.exactLocationKey) private var exactLocation = false
    @AppStorage(WatchContext.motionKey) private var motionEnabled = false
    @AppStorage(WatchContext.contactsKey) private var contactsEnabled = false

    var body: some View {
        Toggle("Заряд и устройство", isOn: $batteryEnabled)
            .onChange(of: batteryEnabled) { _, _ in WatchContext.shared.preferencesChanged() }
        ContextConsentToggle(label: "Здоровье, сон и тренировки", enabled: $healthEnabled,
                             failure: "Проверьте разрешения «Здоровья» и поддержку HealthKit в подписи приложения.",
                             request: WatchContext.shared.requestHealthAccess)
        ContextConsentToggle(label: "Календарь", enabled: $calendarEnabled,
                             failure: "Откройте настройки конфиденциальности и разрешите доступ к календарям.",
                             request: WatchContext.shared.requestCalendarAccess)
        ContextConsentToggle(label: "Напоминания", enabled: $remindersEnabled,
                             failure: "Откройте настройки конфиденциальности и разрешите доступ к напоминаниям.",
                             request: WatchContext.shared.requestRemindersAccess)
        ContextConsentToggle(label: "Геопозиция", enabled: $locationEnabled,
                             failure: "Разрешите геопозицию при использовании приложения.",
                             request: WatchContext.shared.requestLocationAccess)
        if locationEnabled {
            Toggle("Точные координаты", isOn: $exactLocation)
                .onChange(of: exactLocation) { _, _ in WatchContext.shared.preferencesChanged() }
        }
        ContextConsentToggle(label: "Движение и активность", enabled: $motionEnabled,
                             failure: "Разрешите доступ к данным о движении.",
                             request: WatchContext.shared.requestMotionAccess)
        ContextConsentToggle(label: "Звонки по контактам", enabled: $contactsEnabled,
                             failure: "Разрешите доступ к контактам в настройках конфиденциальности.",
                             request: WatchContext.shared.requestContactsAccess)
            .onAppear { WatchContext.shared.syncContactsPreference() }
        Text("Разрешённые данные датчиков, сна, тренировок, календаря, напоминаний и движения передаются с запросом на ваш сервер. Контакты остаются только на часах.")
            .font(.caption2).foregroundStyle(.secondary)
    }
}

@MainActor
private struct ContextConsentToggle: View {
    let label: String
    @Binding var enabled: Bool
    let failure: String
    let request: () async throws -> Void
    @State private var requesting = false
    @State private var failed = false

    var body: some View {
        Toggle(label, isOn: Binding(get: { enabled }, set: { newValue in
            failed = false
            if newValue {
                requesting = true
                Task {
                    defer { requesting = false }
                    do {
                        try await request()
                        enabled = true
                    } catch {
                        failed = true
                    }
                    WatchContext.shared.preferencesChanged()
                }
            } else {
                enabled = false
                WatchContext.shared.preferencesChanged()
            }
        })).disabled(requesting)
        if failed { Text(failure).font(.caption2).foregroundStyle(.secondary) }
    }
}

private struct NumericSetting: View {
    let parameter: Tuning.Parameter
    @AppStorage private var value: Double

    init(parameter: Tuning.Parameter) {
        self.parameter = parameter
        _value = AppStorage(wrappedValue: parameter.defaultValue, parameter.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(parameter.title).font(.footnote)
            Text(value, format: .number.precision(.fractionLength(0...2))).font(.caption2).monospacedDigit()
            Slider(value: $value, in: parameter.range, step: parameter.step) {
                Text(parameter.title)
            }.labelsHidden()
        }
    }
}
