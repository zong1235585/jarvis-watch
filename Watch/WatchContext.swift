import CoreLocation
#if canImport(Contacts)
import Contacts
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
    static let locationKey = "sendApproximateLocationWithVoice"
    static let contactsKey = "allowContactsForCalls"
    private var pendingCallFollowup = false
    private let store = HKHealthStore.isHealthDataAvailable() ? HKHealthStore() : nil
    private let device = WKInterfaceDevice.current()
    private let calendarReader = CalendarReader()
    private var calendarTask: Task<Void, Never>?
    private var agenda: WatchCalendar?
    private var locationManager: CLLocationManager?
    private var locationConsent: CheckedContinuation<Bool, Never>?
    private var location: WatchLocation?
    private var queries: [Task<Void, Never>] = []
    private var readings: [String: WatchMetric] = [:]
    private var sessionActive = false
    private var lastRefresh: Date?
    private var calendarAtRefresh = Calendar.current

    private struct Quantity {
        let name: String
        let type: HKQuantityType
        let unit: HKUnit
        let symbol: String
    }

    private let totals = [
        Quantity(name: "steps_today", type: HKQuantityType(.stepCount), unit: .count(), symbol: "count"),
        Quantity(name: "walking_distance_today", type: HKQuantityType(.distanceWalkingRunning), unit: .meterUnit(with: .kilo), symbol: "km"),
        Quantity(name: "cycling_distance_today", type: HKQuantityType(.distanceCycling), unit: .meterUnit(with: .kilo), symbol: "km"),
        Quantity(name: "active_energy_today", type: HKQuantityType(.activeEnergyBurned), unit: .kilocalorie(), symbol: "kcal")
    ]

    func requestHealthAccess() async throws {
        guard let store else { throw ContextError.unavailable }
        var types = Set<HKObjectType>(totals.map(\.type))
        types.insert(HKQuantityType(.heartRate))
        try await store.requestAuthorization(toShare: [], read: types)
    }

    private enum ContextError: Error { case unavailable }

    func requestCalendarAccess() async throws {
        guard try await calendarReader.requestAccess() else { throw ContextError.unavailable }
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
        if let locationManager { return locationManager }
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        manager.delegate = self
        locationManager = manager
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
        location = WatchLocation(latitude: sample.coordinate.latitude, longitude: sample.coordinate.longitude,
                                 measuredAt: sample.timestamp)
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
        lastRefresh = nil
        calendarTask?.cancel()
        calendarTask = nil
        agenda = nil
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
        if UserDefaults.standard.bool(forKey: Self.healthKey) {
            if let lastRefresh, calendar.timeZone == calendarAtRefresh.timeZone,
               calendar.isDate(now, inSameDayAs: lastRefresh),
               (0...120).contains(now.timeIntervalSince(lastRefresh)) {
                metrics = readings
            }
            // Capture fresh values for a follow-up; this turn uses its already completed queries.
            if lastRefresh.map({ now.timeIntervalSince($0) >= 30 }) ?? true { refreshHealth(at: now) }
        }
        if device.isBatteryMonitoringEnabled {
            let battery = Double(device.batteryLevel)
            if (0...1).contains(battery) {
                metrics["watch_battery"] = WatchMetric(value: (battery * 100).rounded(), unit: "percent", measuredAt: now)
            }
        }
        let watchLocation: WatchLocation?
        if UserDefaults.standard.bool(forKey: Self.locationKey), let manager = locationManager,
           isLocationAuthorized(manager), let location, (0...900).contains(now.timeIntervalSince(location.measuredAt)) {
            watchLocation = location
        } else {
            watchLocation = nil
        }
        let events = UserDefaults.standard.bool(forKey: Self.calendarKey)
            && EKEventStore.authorizationStatus(for: .event) == .fullAccess ? agenda : nil
        guard !metrics.isEmpty || watchLocation != nil || events != nil || pendingCallFollowup else { return nil }
        return WatchVoiceContext(timeZone: calendar.timeZone.identifier, metrics: metrics,
                                 calendar: events, location: watchLocation,
                                 callFollowup: pendingCallFollowup ? true : nil)
    }

    private func refreshHealth(at now: Date) {
        guard let store, UserDefaults.standard.bool(forKey: Self.healthKey) else { return }
        queries.forEach { $0.cancel() }
        queries.removeAll()
        readings.removeAll()
        calendarAtRefresh = .current
        lastRefresh = now
        let dayStart = calendarAtRefresh.startOfDay(for: now)
        let today = HKQuery.predicateForSamples(withStart: dayStart, end: now, options: .strictEndDate)
        for metric in totals {
            queries.append(Task {
                let query = HKStatisticsCollectionQueryDescriptor(
                    predicate: .quantitySample(type: metric.type, predicate: today), options: .cumulativeSum,
                    anchorDate: dayStart, intervalComponents: DateComponents(day: 1))
                guard let stats = try? await query.result(for: store),
                      let amount = stats.statistics(for: now)?.sumQuantity()?.doubleValue(for: metric.unit),
                      amount.isFinite, amount >= 0, !Task.isCancelled else { return }
                readings[metric.name] = WatchMetric(value: amount, unit: metric.symbol, measuredAt: now, periodStart: dayStart)
            })
        }
        queries.append(Task {
            let recent = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-86400), end: now,
                                                     options: [.strictStartDate, .strictEndDate])
            let query = HKSampleQueryDescriptor(
                predicates: [.quantitySample(type: HKQuantityType(.heartRate), predicate: recent)],
                sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1)
            guard let sample = try? await query.result(for: store).first, !Task.isCancelled else { return }
            let rate = sample.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute()))
            guard rate.isFinite, rate > 0 else { return }
            readings["heart_rate"] = WatchMetric(value: rate, unit: "bpm", measuredAt: sample.endDate)
        })
    }
}

private actor CalendarReader {
    private lazy var store = EKEventStore()

    func requestAccess() async throws -> Bool {
        try await store.requestFullAccessToEvents()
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
}
