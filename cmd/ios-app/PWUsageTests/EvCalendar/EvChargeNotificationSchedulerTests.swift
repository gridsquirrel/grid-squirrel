import Foundation
@testable import PWUsage
import PWUsageCore
import Testing
import UserNotifications

@MainActor
final class SpyNotificationCenter: EvChargeNotificationCenter {
    var status: UNAuthorizationStatus = .authorized
    var holdAdd = false
    var adding: CheckedContinuation<Void, Never>?
    var pendingIDs: [String] = []
    var deliveredIDs: [String] = []
    private(set) var addedRequests: [UNNotificationRequest] = []
    private(set) var removedIDs: [String] = []
    private(set) var requestAuthorizationCount = 0

    func authorizationStatus() async -> UNAuthorizationStatus { status }

    func requestAuthorization() async throws -> Bool {
        requestAuthorizationCount += 1
        status = .authorized
        return true
    }

    func pendingNotificationIdentifiers() async -> [String] { pendingIDs }

    func deliveredNotificationIdentifiers() async -> [String] { deliveredIDs }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        deliveredIDs.removeAll { identifiers.contains($0) }
    }

    func addNotificationRequest(_ request: UNNotificationRequest) async throws {
        if holdAdd { await withCheckedContinuation { adding = $0 } }
        addedRequests.append(request)
        if !pendingIDs.contains(request.identifier) { pendingIDs.append(request.identifier) }
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        removedIDs.append(contentsOf: identifiers)
        pendingIDs.removeAll { identifiers.contains($0) }
    }
}

@MainActor
@Suite("EV charge notification scheduler")
struct EvChargeNotificationSchedulerTests {
    @Test("Device requests preserve the charge sound, deep link and site-local calendar trigger")
    func deviceRequest() async throws {
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SpyNotificationCenter()
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        let now = EvPlanFixtures.date("2026-12-07T18:00:00Z")
        let forecast = EvPlanFixtures.reminderForecast()
        _ = await scheduler.sync(siteID: "site-1", forecast: forecast, now: now)
        let req = try #require(center.addedRequests.first)
        #expect(Bundle.main.url(forResource: "ChargeTap", withExtension: "wav") != nil)
        #expect(req.content.sound == UNNotificationSound(named: UNNotificationSoundName("ChargeTap.wav")))
        #expect(req.content.userInfo["deepLink"] as? String == "pwusage://smart-shift?siteId=site-1&jobId=car-1")

        let trigger = try #require(req.trigger as? UNCalendarNotificationTrigger)
        let plan = try #require(EvChargeNotificationPlanner.planNotifications(
            siteID: forecast.siteId, forecast: forecast, now: now, deliveredCycleKeys: []).first)
        #expect(!trigger.repeats)
        #expect(trigger.dateComponents.timeZone == TimeZone(identifier: forecast.timeZone))
        #expect(trigger.dateComponents.date == plan.fireDate)
    }

    @Test func devicePermissionMapping() async {
        let center = SpyNotificationCenter()
        let states: [(UNAuthorizationStatus, ChargeReminderPermission)] = [
            (.authorized, .authorized), (.denied, .denied), (.notDetermined, .notDetermined),
            (.provisional, .provisional), (.ephemeral, .ephemeral)
        ]
        for (status, expected) in states {
            center.status = status
            #expect(await center.permission() == expected)
        }
    }
}

extension EvCalendarLocationTests {
    @Test("A location saved after switching clears only the original home", arguments: [true, false])
    func switchDuringLocationSave(returnEarly: Bool) async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.setWriteNext(try SolarSetupFixture.fetch())
        await harness.setupAPI.pauseLocationSave()
        let coordinator = makeCoordinator(harness)
        let scope = try #require(coordinator.solarScope)
        await coordinator.evCalendar.applyForecast(api.forecast)
        let center = SpyNotificationCenter()
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        coordinator.evCalendar.reminders.scheduler = EvChargeNotificationScheduler(
            center: center, userDefaults: defaults)
        center.pendingIDs = ["ev-charge-site-a-car-1", "ev-charge-site-b-car-1"]
        let save = Task { await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") }
        try await eventuallyAsync { await harness.setupAPI.count("saveLocation") == 1 }
        coordinator.selectSite("site-b")
        let other = try #require(coordinator.solarScope)
        if returnEarly {
            coordinator.selectSite("site-a")
            api.failure = URLError(.notConnectedToInternet)
        }
        await harness.setupAPI.resumeLocationSave()
        #expect(await save.value == .cancelled)
        #expect(center.pendingIDs == ["ev-charge-site-b-car-1"])
        #expect(!coordinator.evCalendar.store.needsLocationForecast(for: other))
        #expect(coordinator.evCalendar.store.needsLocationForecast(for: scope))
        #expect(coordinator.evCalendar.awaitingLocationForecast == returnEarly)
        if returnEarly {
            #expect(coordinator.evCalendar.forecast.refreshFailed)
            guard case .failed = coordinator.evCalendar.forecast.state else {
                Issue.record("Expected a retryable forecast")
                return
            }
        } else {
            coordinator.selectSite("site-a")
        }
        #expect(coordinator.evCalendar.awaitingLocationForecast)
        #expect(coordinator.evCalendar.displayedForecast == nil)
    }

    @Test("A lost location reply hides only the affected plan until verified", arguments: [true, false])
    func lostLocationReply(switchHome: Bool) async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.pauseLocationSave()
        await harness.setupAPI.failLocationSave(URLError(.networkConnectionLost))
        let coordinator = makeCoordinator(harness)
        let scope = try #require(coordinator.solarScope)
        await coordinator.evCalendar.applyForecast(api.forecast)
        let center = SpyNotificationCenter()
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        coordinator.evCalendar.reminders.scheduler = EvChargeNotificationScheduler(
            center: center, userDefaults: defaults)
        center.pendingIDs = ["ev-charge-site-a-car-1", "ev-charge-site-b-car-1"]
        let save = Task { await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") }
        try await eventuallyAsync { await harness.setupAPI.count("saveLocation") == 1 }
        if switchHome { coordinator.selectSite("site-b") }
        await harness.setupAPI.resumeLocationSave()
        #expect(await save.value == (switchHome ? .cancelled : .failed))
        #expect(center.pendingIDs == ["ev-charge-site-b-car-1"])
        #expect(coordinator.evCalendar.store.needsLocationForecast(for: scope))
        #expect(coordinator.evCalendar.forecast.refreshFailed == !switchHome)
        if switchHome { coordinator.selectSite("site-a") }
        #expect(coordinator.evCalendar.displayedForecast == nil)
        #expect(coordinator.evCalendar.awaitingLocationForecast)
        #expect(await coordinator.evCalendar.syncLinkedCalendars())
        #expect(!coordinator.evCalendar.store.needsLocationForecast(for: scope))
    }

    @Test("A queued location sync invalidates reminders before another switch")
    func queuedLocationCleanup() async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.setWriteNext(try SolarSetupFixture.fetch())
        await harness.setupAPI.pauseLocationSave()
        let coordinator = makeCoordinator(harness)
        let scope = try #require(coordinator.solarScope)
        let center = SpyNotificationCenter()
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        coordinator.evCalendar.reminders.scheduler = EvChargeNotificationScheduler(
            center: center, userDefaults: defaults)
        let save = Task { await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") }
        try await eventuallyAsync { await harness.setupAPI.count("saveLocation") == 1 }
        coordinator.selectSite("site-b")
        coordinator.selectSite("site-a")
        center.pendingIDs = ["ev-charge-site-a-car-1", "ev-charge-site-b-car-1"]
        let gate = WriteGate()
        coordinator.evCalendar.locationSync = Task { await gate.pass() }
        defer { Task { await gate.open() } }
        await harness.setupAPI.resumeLocationSave()
        try await eventually { coordinator.evCalendar.awaitingLocationForecast }
        coordinator.selectSite("site-b")
        await gate.open()
        #expect(await save.value == .cancelled)
        #expect(coordinator.evCalendar.store.needsLocationForecast(for: scope))
        try await eventually { center.pendingIDs == ["ev-charge-site-b-car-1"] }
        #expect(api.forcedSyncCount == 0)
    }

    @Test("Launch clears stale reminders before scheduling a replacement", arguments: [true, false])
    func restorePendingReminder(marker: Bool) async throws {
        let coordinator = makeCoordinator(await AutomaticForecastHarness(seedDetected: false))
        let scope = try #require(coordinator.solarScope)
        let center = SpyNotificationCenter()
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        coordinator.evCalendar.reminders.scheduler = scheduler
        center.pendingIDs = ["ev-charge-site-a-car-1", "ev-charge-site-b-car-1"]
        if marker {
            try coordinator.evCalendar.store.markLocationPending(for: scope)
        } else {
            let stale = EvPlanFixtures.forecast(siteID: "site-a", hasStaleTripEstimates: true)
            try coordinator.evCalendar.store.save(
                EvPlanSnapshot(forecast: stale, trips: [], savedAt: Date()), for: scope)
        }
        coordinator.restoreLaunchCache(nil, sessionVerified: false)
        #expect(coordinator.evCalendar.awaitingLocationForecast)
        let fixture = EvPlanFixtures.reminderForecast()
        let forecast = EvPlanFixtures.forecast(
            siteID: "site-a", generatedAt: fixture.generatedAt, vehicles: fixture.vehicles)
        _ = await scheduler.sync(
            siteID: "site-a", forecast: forecast, now: EvPlanFixtures.date("2026-12-07T18:00:00Z"))
        #expect(center.removedIDs.contains("ev-charge-site-a-car-1"))
        #expect(center.pendingIDs.count == 2)
        #expect(center.pendingIDs.contains("ev-charge-site-b-car-1"))
    }

    @Test("A failed move clears only this home’s reminders, including additions in progress", arguments: [true, false])
    func clearOldReminder(hold: Bool) async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.setWriteNext(try SolarSetupFixture.fetch())
        let coordinator = makeCoordinator(harness)
        let center = SpyNotificationCenter()
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        coordinator.evCalendar.reminders.scheduler = scheduler
        let now = EvPlanFixtures.date("2026-12-07T18:00:00Z")
        let fixture = EvPlanFixtures.reminderForecast()
        let forecast = EvPlanFixtures.forecast(
            siteID: "site-a", generatedAt: fixture.generatedAt, vehicles: fixture.vehicles)
        center.pendingIDs = ["ev-charge-site-b-car-1"]
        center.holdAdd = hold
        let schedule = Task { await scheduler.sync(siteID: "site-a", forecast: forecast, now: now) }
        if hold {
            try await eventually { center.adding != nil }
        } else {
            _ = await schedule.value
            #expect(center.pendingIDs.count == 2)
        }
        let scope = try #require(coordinator.solarScope)
        let oldRead = try await startPreMoveRead(coordinator, hold: hold)
        let save = Task { await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") }
        if let oldRead {
            try await eventually { coordinator.evCalendar.awaitingLocationForecast }
            // Cleanup already owns the scheduler. Let a stale response finish
            // without queueing another sync behind the held notification.
            coordinator.evCalendar.reminders.scheduler = nil
            api.releaseForecast()
            #expect(await oldRead.value == false)
            coordinator.evCalendar.reminders.scheduler = scheduler
            #expect(coordinator.evCalendar.forecast.live == nil)
            #expect(coordinator.evCalendar.store.needsLocationForecast(for: scope))
            api.failure = URLError(.notConnectedToInternet)
            center.holdAdd = false
            center.adding?.resume()
        }
        _ = await schedule.value
        #expect(await save.value == .shared)
        #expect(coordinator.evCalendar.store.needsLocationForecast(for: scope))
        #expect(coordinator.evCalendar.forecast.live == nil)
        #expect(center.pendingIDs == ["ev-charge-site-b-car-1"])
        _ = await scheduler.sync(siteID: "site-a", forecast: forecast, now: now)
        #expect(center.pendingIDs.count == 2)
    }

    private func startPreMoveRead(_ coordinator: DashboardCoordinator, hold: Bool) async throws -> Task<Bool, Never>? {
        guard hold else {
            api.failure = URLError(.notConnectedToInternet)
            return nil
        }
        api.holdForecast = true
        let read = Task { await coordinator.evCalendar.refreshForecast() }
        try await eventually { api.forecastIsPending }
        api.holdForecast = false
        return read
    }
}
