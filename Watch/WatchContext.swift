import CoreLocation
#if canImport(Contacts)
import Contacts
#endif
#if canImport(CoreMotion)
import CoreMotion
#endif
import EventKit
import Foundation
import HealthKit
import WatchKit

/// Start one-shot reads while the user speaks. Upload only uses completed results.
@MainActor
final class WatchContext: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = WatchContext()
    static let healthKey = "sendHealthWithVoice"
    static let batteryKey = "sendWatchBatteryWithVoice"
    static let calendarKey = "sendCalendarWithVoice"
    static let remindersKey = "sendRemindersWithVoice"
    static let locationKey = "sendApproximateLocationWithVoice"
    static let exactLocationKey = "sendExactLocationWithVoice"
    static let motionKey = "sendMotionWithVoice"
    static let contactsKey = "allowContactsForCalls"

    private let store = HKHealthStore.isHealthDataAvailable() ? HKHealthStore() : nil
    private let device = WKInterfaceDevice.current()
    private let calendarReader = CalendarReader()
    private var calendarTask: Task<Void, Never>?
    private var agenda: WatchCalendar?
    private var remindersTask: Task<Void, Never>?
    private var remindersList: [WatchReminder]?
    private var motionTask: Task<Void, Never>?
    private var motionSummary: WatchMotionSummary?
    private var locationManager: CLLocationManager?
    private var locationConsent: CheckedContinuation<Bool, Never>?
    private var location: CLLocation?
    private var queries: [Task<Void, Never>] = []
    private var readings: [String: WatchMetric] = [:]
    private var sleepSummary: WatchSleepSummary?
    private var workoutSummary: WatchWorkoutSummary?
    private var sessionActive = false
    private var pendingCallFollowup = false
    private var lastRefresh: Date?
    private var calendarAtRefresh = Calendar.current

    private struct Quantity {
        let name: String
        let type: HKQuantityType
        let unit: HKUnit
        let symbol: String
    }

    private let dailyTotals = [
        Quantity(name: "steps_today", type: HKQuantityType(.stepCount), unit: .count(), symbol: "count"),
        Quantity(name: "walking_distance_today", type: HKQuantityType(.distanceWalkingRunning), unit: .meterUnit(with: .kilo), symbol: "km"),
        Quantity(name: "cycling_distance_today", type: HKQuantityType(.distanceCycling), unit: .meterUnit(with: .kilo), symbol: "km"),
        Quantity(name: "swimming_distance_today", type: HKQuantityType(.distanceSwimming), unit: .meterUnit(with: .kilo), symbol: "km"),
        Quantity(name: "flights_climbed_today", type: HKQuantityType(.flightsClimbed), unit: .count(), symbol: "count"),
        Quantity(name: "active_energy_today", type: HKQuantityType(.activeEnergyBurned), unit: .kilocalorie(), symbol: "kcal"),
        Quantity(name: "basal_energy_today", type: HKQuantityType(.basalEnergyBurned), unit: .kilocalorie(), symbol: "kcal"),
        Quantity(name: "exercise_minutes_today", type: HKQuantityType(.appleExerciseTime), unit: .minute(), symbol: "min"),
        Quantity(name: "stand_minutes_today", type: HKQuantityType(.appleStandTime), unit: .minute(), symbol: "min"),
        Quantity(name: "daylight_minutes_today", type: HKQuantityType(.timeInDaylight), unit: .minute(), symbol: "min"),
    ]

    private let latestSamples: [(name: String, type: HKQuantityType, unit: HKUnit, symbol: String, scale: Double)] = [
        ("heart_rate", HKQuantityType(.heartRate), HKUnit.count().unitDivided(by: .minute()), "bpm", 1),
        ("resting_heart_rate", HKQuantityType(.restingHeartRate), HKUnit.count().unitDivided(by: .minute()), "bpm", 1),
        ("walking_heart_rate", HKQuantityType(.walkingHeartRateAverage), HKUnit.count().unitDivided(by: .minute()), "bpm", 1),
        ("hrv_sdnn", HKQuantityType(.heartRateVariabilitySDNN), HKUnit.secondUnit(with: .milli), "ms", 1),
        ("blood_oxygen", HKQuantityType(.oxygenSaturation), .percent(), "percent", 100),
        ("respiratory_rate", HKQuantityType(.respiratoryRate), HKUnit.count().unitDivided(by: .minute()), "breaths/min", 1),
        ("wrist_temperature", HKQuantityType(.appleSleepingWristTemperature), .degreeCelsius(), "degC", 1),
        ("vo2_max", HKQuantityType(.vo2Max), HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute())), "mL/kg/min", 1),
    ]

    private enum ContextError: Error { case unavailable }

    func requestHealthAccess() async throws {
        guard let store else { throw ContextError.unavailable }
        var types = Set<HKObjectType>(dailyTotals.map(\.type))
        for item in latestSamples { types.insert(item.type) }
        types.insert(HKCategoryType(.sleepAnalysis))
        types.insert(HKObjectType.workoutType())
        try await store.requestAuthorization(toShare: [], read: types)
    }

    func requestCalendarAccess() async throws {
        guard try await calendarReader.requestAccess() else { throw ContextError.unavailable }
    }

    func requestRemindersAccess() async throws {
        guard try await calendarReader.requestRemindersAccess() else { throw ContextError.unavailable }
    }

    func requestContactsAccess() async throws {
        #if canImport(Contacts)
        let store = CNContactStore()
        let granted = try await store.requestAccess(for: .contacts)
        guard granted || Self.isContactsAuthorizedStatus(CNContactStore.authorizationStatus(for: .contacts)) else {
            throw ContextError.unavailable
        }
        #else
        throw ContextError.unavailable
        #endif
    }

    #if canImport(Contacts)
    static func isContactsAuthorizedStatus(_ status: CNAuthorizationStatus) -> Bool {
        if status == .authorized { return true }
        if #available(watchOS 11.0, *), status == .limited { return true }
        return false
    }
    #endif

    func syncContactsPreference() {
        #if canImport(Contacts)
        if UserDefaults.standard.object(forKey: Self.contactsKey) == nil,
           Self.isContactsAuthorizedStatus(CNContactStore.authorizationStatus(for: .contacts)) {
            UserDefaults.standard.set(true, forKey: Self.contactsKey)
        }
        #endif
    }

    func requestMotionAccess() async throws {
        #if canImport(CoreMotion)
        guard CMMotionActivityManager.isActivityAvailable() else { throw ContextError.unavailable }
        let manager = CMMotionActivityManager()
        let status = await withCheckedContinuation { continuation in
            let now = Date()
            manager.queryActivityStarting(from: now.addingTimeInterval(-60), to: now, to: OperationQueue()) { _, error in
                let auth = CMMotionActivityManager.authorizationStatus()
                continuation.resume(returning: error == nil && (auth == .authorized || auth == .notDetermined))
            }
        }
        guard status || CMMotionActivityManager.authorizationStatus() == .authorized else {
            throw ContextError.unavailable
        }
        #else
        throw ContextError.unavailable
        #endif
    }

    func setCallFollowup(_ active: Bool) {
        pendingCallFollowup = active
    }

    func requestLocationAccess() async throws {
        let manager = getLocationManager()
        if manager.authorizationStatus == .notDetermined {
            guard locationConsent == nil else { throw ContextError.unavailable }
            let granted = await withCheckedContinuation { continuation in
                locationConsent = continuation
                manager.requestWhenInUseAuthorization()
            }
            if !granted { throw ContextError.unavailable }
        } else if !isLocationAuthorized(manager) {
            throw ContextError.unavailable
        }
    }

    private func getLocationManager() -> CLLocationManager {
        let manager: CLLocationManager
        if let existing = locationManager {
            manager = existing
        } else {
            manager = CLLocationManager()
            manager.delegate = self
            locationManager = manager
        }
        let exact = UserDefaults.standard.bool(forKey: Self.exactLocationKey)
        manager.desiredAccuracy = exact ? kCLLocationAccuracyBest : kCLLocationAccuracyReduced
        return manager
    }

    private func isLocationAuthorized(_ manager: CLLocationManager) -> Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        let granted = isLocationAuthorized(manager)
        if !granted { location = nil }
        locationConsent?.resume(returning: granted)
        locationConsent = nil
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard sessionActive, UserDefaults.standard.bool(forKey: Self.locationKey),
              isLocationAuthorized(manager), let sample = locations.last,
              sample.horizontalAccuracy >= 0, CLLocationCoordinate2DIsValid(sample.coordinate) else { return }
        location = sample
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if !isLocationAuthorized(manager) { location = nil }
    }

    func sessionChanged(active: Bool) {
        sessionActive = active
        if !active { pendingCallFollowup = false }
        preferencesChanged()
    }

    func preferencesChanged() {
        queries.forEach { $0.cancel() }
        queries.removeAll()
        readings.removeAll()
        sleepSummary = nil
        workoutSummary = nil
        lastRefresh = nil
        calendarTask?.cancel()
        calendarTask = nil
        agenda = nil
        remindersTask?.cancel()
        remindersTask = nil
        remindersList = nil
        motionTask?.cancel()
        motionTask = nil
        motionSummary = nil
        locationManager?.stopUpdatingLocation()
        location = nil
        let batteryEnabled = UserDefaults.standard.object(forKey: Self.batteryKey) as? Bool ?? true
        device.isBatteryMonitoringEnabled = sessionActive && batteryEnabled
        if sessionActive {
            let now = Date()
            refreshHealth(at: now)
            if UserDefaults.standard.bool(forKey: Self.calendarKey) {
                calendarTask = Task {
                    let events = await calendarReader.snapshot(from: now)
                    if !Task.isCancelled { agenda = events }
                }
            }
            if UserDefaults.standard.bool(forKey: Self.remindersKey) {
                remindersTask = Task {
                    let items = await calendarReader.remindersSnapshot()
                    if !Task.isCancelled { remindersList = items }
                }
            }
            if UserDefaults.standard.bool(forKey: Self.motionKey) {
                motionTask = Task {
                    let summary = await Self.readMotionSummary(now: now)
                    if !Task.isCancelled { motionSummary = summary }
                }
            }
            if UserDefaults.standard.bool(forKey: Self.locationKey) {
                let manager = getLocationManager()
                if isLocationAuthorized(manager) {
                    if let cached = manager.location { locationManager(manager, didUpdateLocations: [cached]) }
                    manager.requestLocation()
                }
            }
        }
    }

    func snapshot(at now: Date = Date()) -> WatchVoiceContext? {
        guard sessionActive else { return nil }
        let calendar = Calendar.current
        var metrics: [String: WatchMetric] = [:]
        var sleep: WatchSleepSummary?
        var workout: WatchWorkoutSummary?
        if UserDefaults.standard.bool(forKey: Self.healthKey) {
            if let lastRefresh, calendar.timeZone == calendarAtRefresh.timeZone,
               calendar.isDate(now, inSameDayAs: lastRefresh),
               (0...120).contains(now.timeIntervalSince(lastRefresh)) {
                metrics = readings
                sleep = sleepSummary
                workout = workoutSummary
            }
            if lastRefresh.map({ now.timeIntervalSince($0) >= 30 }) ?? true { refreshHealth(at: now) }
        }
        let batteryEnabled = UserDefaults.standard.object(forKey: Self.batteryKey) as? Bool ?? true
        var deviceInfo: WatchDeviceInfo?
        if batteryEnabled {
            if device.isBatteryMonitoringEnabled {
                let battery = Double(device.batteryLevel)
                if (0...1).contains(battery) {
                    metrics["watch_battery"] = WatchMetric(value: (battery * 100).rounded(), unit: "percent", measuredAt: now)
                }
            }
            let batteryState: String = switch device.batteryState {
            case .charging: "charging"
            case .full: "full"
            case .unplugged: "unplugged"
            default: "unknown"
            }
            let thermalState: String = switch ProcessInfo.processInfo.thermalState {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "unknown"
            }
            deviceInfo = WatchDeviceInfo(
                batteryState: batteryState,
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                thermalState: thermalState,
                watchOSVersion: device.systemVersion,
                model: device.localizedModel
            )
        }
        let watchLocation: WatchLocation?
        if UserDefaults.standard.bool(forKey: Self.locationKey), let manager = locationManager,
           isLocationAuthorized(manager), let sample = location,
           (0...900).contains(now.timeIntervalSince(sample.timestamp)) {
            let exact = UserDefaults.standard.bool(forKey: Self.exactLocationKey)
            watchLocation = WatchLocation(
                latitude: sample.coordinate.latitude,
                longitude: sample.coordinate.longitude,
                measuredAt: sample.timestamp,
                exact: exact,
                altitudeM: sample.verticalAccuracy >= 0 ? sample.altitude : nil,
                speedMps: sample.speed >= 0 ? sample.speed : nil,
                accuracyM: sample.horizontalAccuracy >= 0 ? sample.horizontalAccuracy : nil
            )
        } else {
            watchLocation = nil
        }
        let events = UserDefaults.standard.bool(forKey: Self.calendarKey)
            && EKEventStore.authorizationStatus(for: .event) == .fullAccess ? agenda : nil
        let reminders = UserDefaults.standard.bool(forKey: Self.remindersKey)
            && EKEventStore.authorizationStatus(for: .reminder) == .fullAccess ? remindersList : nil
        let motion = UserDefaults.standard.bool(forKey: Self.motionKey) ? motionSummary : nil

        let context = WatchVoiceContext(
            timeZone: calendar.timeZone.identifier,
            metrics: metrics,
            calendar: events,
            location: watchLocation,
            callFollowup: pendingCallFollowup ? true : nil,
            device: deviceInfo,
            sleep: sleep,
            workout: workout,
            motion: motion,
            reminders: reminders
        )
        return context.hasPayload ? context : nil
    }

    private func refreshHealth(at now: Date) {
        guard let store, UserDefaults.standard.bool(forKey: Self.healthKey) else { return }
        queries.forEach { $0.cancel() }
        queries.removeAll()
        readings.removeAll()
        sleepSummary = nil
        workoutSummary = nil
        calendarAtRefresh = .current
        lastRefresh = now
        let dayStart = calendarAtRefresh.startOfDay(for: now)
        let today = HKQuery.predicateForSamples(withStart: dayStart, end: now, options: .strictEndDate)

        for metric in dailyTotals {
            queries.append(Task {
                let query = HKStatisticsCollectionQueryDescriptor(
                    predicate: .quantitySample(type: metric.type, predicate: today), options: .cumulativeSum,
                    anchorDate: dayStart, intervalComponents: DateComponents(day: 1))
                guard let stats = try? await query.result(for: store),
                      let amount = stats.statistics(for: now)?.sumQuantity()?.doubleValue(for: metric.unit),
                      amount.isFinite, amount >= 0, !Task.isCancelled else { return }
                readings[metric.name] = WatchMetric(value: (amount * 100).rounded() / 100, unit: metric.symbol,
                                                    measuredAt: now, periodStart: dayStart)
            })
        }

        let recent24 = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-86400), end: now,
                                                   options: [.strictStartDate, .strictEndDate])
        let recent7d = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-7 * 86400), end: now,
                                                   options: [.strictStartDate, .strictEndDate])
        for item in latestSamples {
            queries.append(Task {
                let pred = (item.name == "vo2_max" || item.name == "resting_heart_rate" || item.name == "wrist_temperature")
                    ? recent7d : recent24
                let query = HKSampleQueryDescriptor(
                    predicates: [.quantitySample(type: item.type, predicate: pred)],
                    sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
                guard let sample = try? await query.result(for: store).first, !Task.isCancelled else { return }
                let raw = sample.quantity.doubleValue(for: item.unit) * item.scale
                guard raw.isFinite, (raw > 0 || item.name == "wrist_temperature") else { return }
                readings[item.name] = WatchMetric(value: (raw * 10).rounded() / 10, unit: item.symbol, measuredAt: sample.endDate)
            })
        }

        queries.append(Task {
            let sleepPred = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-30 * 3600), end: now, options: [])
            let desc = HKSampleQueryDescriptor(
                predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: sleepPred)],
                sortDescriptors: [SortDescriptor(\.startDate, order: .forward)])
            guard let samples = try? await desc.result(for: store), !samples.isEmpty, !Task.isCancelled else { return }
            var deep = 0.0, rem = 0.0, core = 0.0, unspec = 0.0, awake = 0.0
            for s in samples {
                let dur = max(0, s.endDate.timeIntervalSince(s.startDate))
                switch HKCategoryValueSleepAnalysis(rawValue: s.value) {
                case .asleepDeep: deep += dur
                case .asleepREM: rem += dur
                case .asleepCore: core += dur
                case .asleepUnspecified: unspec += dur
                case .awake: awake += dur
                default: break
                }
            }
            let totalMin = Int(((deep + rem + core + unspec) / 60).rounded())
            guard totalMin > 0 else { return }
            sleepSummary = WatchSleepSummary(
                totalMinutes: totalMin,
                deepMinutes: Int((deep / 60).rounded()),
                remMinutes: Int((rem / 60).rounded()),
                coreMinutes: Int((core / 60).rounded()),
                awakeMinutes: Int((awake / 60).rounded())
            )
        })

        queries.append(Task {
            let workoutPred = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-48 * 3600), end: now, options: [])
            let desc = HKSampleQueryDescriptor(
                predicates: [.workout(workoutPred)],
                sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
            guard let workout = try? await desc.result(for: store).first, !Task.isCancelled else { return }
            let energy = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?
                .sumQuantity()?.doubleValue(for: .kilocalorie())
            let dist = (workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?.sumQuantity()
                ?? workout.statistics(for: HKQuantityType(.distanceCycling))?.sumQuantity()
                ?? workout.statistics(for: HKQuantityType(.distanceSwimming))?.sumQuantity())?
                .doubleValue(for: .meterUnit(with: .kilo))
            workoutSummary = WatchWorkoutSummary(
                activity: Self.workoutTitle(workout.workoutActivityType),
                durationMinutes: max(1, Int((workout.duration / 60).rounded())),
                energyKcal: energy.map { $0.rounded() },
                distanceKm: dist.map { ($0 * 100).rounded() / 100 }
            )
        })
    }

    private nonisolated static func workoutTitle(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "бег"
        case .walking: return "ходьба"
        case .cycling: return "велосипед"
        case .swimming: return "плавание"
        case .functionalStrengthTraining, .traditionalStrengthTraining: return "силовая тренировка"
        case .yoga: return "йога"
        case .hiking: return "поход"
        case .highIntensityIntervalTraining: return "HIIT"
        default: return "тренировка"
        }
    }

    private nonisolated static func readMotionSummary(now: Date) async -> WatchMotionSummary? {
        #if canImport(CoreMotion)
        guard CMMotionActivityManager.isActivityAvailable(),
              CMMotionActivityManager.authorizationStatus() == .authorized else { return nil }
        return await withCheckedContinuation { continuation in
            let manager = CMMotionActivityManager()
            manager.queryActivityStarting(from: now.addingTimeInterval(-900), to: now, to: OperationQueue()) { items, _ in
                guard let latest = items?.last(where: { !$0.unknown }) else {
                    continuation.resume(returning: nil)
                    return
                }
                let state: String
                if latest.running { state = "running" }
                else if latest.cycling { state = "cycling" }
                else if latest.automotive { state = "automotive" }
                else if latest.walking { state = "walking" }
                else if latest.stationary { state = "stationary" }
                else { state = "unknown" }
                let confidence: String = switch latest.confidence {
                case .high: "high"
                case .medium: "medium"
                default: "low"
                }
                continuation.resume(returning: WatchMotionSummary(state: state, confidence: confidence))
            }
        }
        #else
        return nil
        #endif
    }
}

private actor CalendarReader {
    private lazy var store = EKEventStore()

    func requestAccess() async throws -> Bool {
        try await store.requestFullAccessToEvents()
    }

    func requestRemindersAccess() async throws -> Bool {
        try await store.requestFullAccessToReminders()
    }

    func snapshot(from now: Date) -> WatchCalendar? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let until = now.addingTimeInterval(86400)
        let predicate = store.predicateForEvents(withStart: now, end: until, calendars: nil)
        let events = store.events(matching: predicate).filter {
            $0.endDate > now && $0.startDate < until && $0.status != .canceled
        }.sorted { $0.startDate < $1.startDate }
        let payload = events.prefix(8).map { event in
            let title = (event.title ?? "").components(separatedBy: .controlCharacters).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var byteCount = 0
            let shortened = String(title.unicodeScalars.prefix { scalar in
                byteCount += scalar.utf8.count
                return byteCount <= 80
            })
            return WatchCalendar.Event(title: shortened.isEmpty ? "Событие" : shortened, start: event.startDate,
                                       end: event.endDate, allDay: event.isAllDay)
        }
        return WatchCalendar(from: now, to: until, events: payload, truncated: events.count > payload.count)
    }

    func remindersSnapshot() async -> [WatchReminder]? {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return nil }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                let mapped = (items ?? []).sorted {
                    ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture)
                }.prefix(16).map { item in
                    let raw = (item.title ?? "").components(separatedBy: .controlCharacters).joined(separator: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return WatchReminder(
                        title: raw.isEmpty ? "Напоминание" : String(raw.prefix(100)),
                        due: item.dueDateComponents?.date,
                        list: item.calendar?.title,
                        priority: item.priority > 0 ? item.priority : nil
                    )
                }
                continuation.resume(returning: Array(mapped))
            }
        }
    }
}
