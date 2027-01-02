import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

@MainActor
@Suite("EV charge notification scheduler")
struct EvChargeNotificationSchedulerTests {
    @Test("Sign out clears pending and delivered EV notifications only")
    func clearsAccountNotifications() async throws {
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = ReminderDeliverySpy()
        center.pendingIDs = ["ev-charge-site-car", "other-pending"]
        center.deliveredIDs = ["ev-charge-site-car", "other-delivered"]
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        await scheduler.clearAllNotifications()
        #expect(center.pendingIDs == ["other-pending"])
        #expect(center.deliveredIDs == ["other-delivered"])
    }

    @Test("Schedules local notification with deep link and deduplicates same cycle")
    func schedulesOncePerCycle() async throws {
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let center = ReminderDeliverySpy()
        center.pendingIDs = ["ev-charge-site-1-stale-car"]
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-07T18:00:00Z"))
        let forecast = EvPlanFixtures.reminderForecast()

        let status = await scheduler.sync(siteID: "site-1", forecast: forecast, now: now)
        #expect(status == .authorized)
        #expect(center.removedIDs == ["ev-charge-site-1-stale-car"])
        let req = try #require(center.addedRequests.first)
        #expect(req.link.absoluteString == "pwusage://smart-shift?siteId=site-1&jobId=car-1")

        // Second sync before the notification fires preserves the pending notification without adding a duplicate.
        _ = await scheduler.sync(siteID: "site-1", forecast: forecast, now: now)
        #expect(center.addedRequests.count == 1)
        #expect(center.pendingIDs == ["ev-charge-site-1-car-1"])
        #expect(center.removedIDs == ["ev-charge-site-1-stale-car"])

        // When the charging window moves while still pending, replace the pending notification.
        let movedCharge = EvPlannedChargeSession(
            startAt: "2026-12-07T20:30:00Z", endAt: "2026-12-08T01:00:00Z", deadlineAt: "2026-12-08T08:00:00Z",
            wallKwh: 26, fromSocPct: 45, toSocPct: 80, periodName: "Off-Peak",
            estimatedCost: 2.10, baselineCost: 6.50, estimatedSavings: 4.40,
            usesExportCushion: false, exportCushionKwh: 0, gridKwh: 26, coveredThroughDate: "2026-12-10"
        )
        let movedVehicle = EvVehicleChargePlan(
            vehicleJobId: "car-1", vehicleName: "Model Y", capacityKwh: 75,
            targetStateOfCharge: 80, comfortFloorPct: 20,
            estimatedSoc: forecast.vehicles[0].estimatedSoc,
            status: "planned", total10DayWallKwh: 30, coveredDays: 10,
            dailyTotals: forecast.vehicles[0].dailyTotals,
            charge1: movedCharge
        )
        let movedForecast = EvCalendarForecast(
            siteId: forecast.siteId, timeZone: forecast.timeZone, currencyCode: forecast.currencyCode,
            hasCalendars: true, subscriptions: [], vehicles: [movedVehicle],
            billSummary: forecast.billSummary, generatedAt: forecast.generatedAt
        )
        _ = await scheduler.sync(siteID: "site-1", forecast: movedForecast, now: now)
        #expect(center.addedRequests.count == 2)
        #expect(center.pendingIDs == ["ev-charge-site-1-car-1"])

        // Once delivered (no longer pending), a subsequent sync does not reschedule the same cycle.
        center.pendingIDs.removeAll()
        _ = await scheduler.sync(siteID: "site-1", forecast: movedForecast, now: now)
        #expect(center.addedRequests.count == 2)
        #expect(center.pendingIDs.isEmpty)
    }

    @Test("Clears pending site notifications when authorization is denied")
    func clearsPendingWhenDenied() async throws {
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let center = ReminderDeliverySpy()
        center.status = .denied
        center.pendingIDs = ["ev-charge-site-1-car-1"]
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-07T18:00:00Z"))

        let status = await scheduler.sync(siteID: "site-1", forecast: EvPlanFixtures.reminderForecast(), now: now)
        #expect(status == .denied)
        #expect(center.removedIDs == ["ev-charge-site-1-car-1"])
        #expect(center.addedRequests.isEmpty)
    }

    @Test("Reschedules reminder when a cancelled charge becomes needed again")
    func reschedulesAfterExplicitCancellation() async throws {
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let center = ReminderDeliverySpy()
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-07T18:00:00Z"))
        let planned = EvPlanFixtures.reminderForecast()

        _ = await scheduler.sync(siteID: "site-1", forecast: planned, now: now)
        #expect(center.addedRequests.count == 1)
        #expect(center.pendingIDs == ["ev-charge-site-1-car-1"])

        // Forecast temporarily stops requiring a charge (e.g. tagged-only filter toggled on).
        let noChargeVehicle = EvVehicleChargePlan(
            vehicleJobId: "car-1", vehicleName: "Model Y", capacityKwh: 75,
            targetStateOfCharge: 80, comfortFloorPct: 20,
            estimatedSoc: planned.vehicles[0].estimatedSoc,
            status: "no_charge_needed", total10DayWallKwh: 0, coveredDays: 10,
            dailyTotals: [], charge1: nil
        )
        let noChargeForecast = EvCalendarForecast(
            siteId: planned.siteId, timeZone: planned.timeZone, currencyCode: planned.currencyCode,
            hasCalendars: true, subscriptions: [], vehicles: [noChargeVehicle],
            billSummary: planned.billSummary, generatedAt: planned.generatedAt
        )
        _ = await scheduler.sync(siteID: "site-1", forecast: noChargeForecast, now: now)
        #expect(center.removedIDs == ["ev-charge-site-1-car-1"])
        #expect(center.pendingIDs.isEmpty)

        // Same deadline becomes needed again: cancelled reminder never fired, so it must reschedule.
        _ = await scheduler.sync(siteID: "site-1", forecast: planned, now: now)
        #expect(center.addedRequests.count == 2)
        #expect(center.pendingIDs == ["ev-charge-site-1-car-1"])
    }

    @Test func failedDeliveryCanBeRetried() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = ReminderDeliverySpy()
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        let now = EvPlanFixtures.date("2026-12-07T18:00:00Z")
        let forecast = EvPlanFixtures.reminderForecast()
        center.failAdd = true
        _ = await scheduler.sync(siteID: forecast.siteId, forecast: forecast, now: now)
        #expect(center.pendingIDs.isEmpty)
        center.failAdd = false
        _ = await scheduler.sync(siteID: forecast.siteId, forecast: forecast, now: now)
        #expect(center.addedRequests.count == 1)
        #expect(center.pendingIDs == ["ev-charge-site-1-car-1"])
    }

    @Test func signOutWaitsForSuspendedDeliveryBeforeCleanup() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = ReminderDeliverySpy()
        let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
        let now = EvPlanFixtures.date("2026-12-07T18:00:00Z")
        let forecast = EvPlanFixtures.reminderForecast()
        center.holdAdd = true
        let first = Task { await scheduler.sync(siteID: forecast.siteId, forecast: forecast, now: now) }
        try await eventually { center.adding != nil }
        let cleanup = scheduler.beginClearingNotifications()
        center.holdAdd = false
        center.adding?.resume()
        center.adding = nil
        _ = await first.value
        await cleanup.value
        #expect(center.addedRequests.count == 1)
        #expect(center.pendingIDs.isEmpty)
        _ = await scheduler.sync(siteID: forecast.siteId, forecast: forecast, now: now)
        #expect(center.addedRequests.count == 2)
    }

    @Test func deliveredCycleStaysSuppressedAcrossRelaunchUntilSignOut() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = ReminderDeliverySpy()
        let now = EvPlanFixtures.date("2026-12-07T18:00:00Z")
        let forecast = EvPlanFixtures.reminderForecast()
        func relaunch() async {
            let scheduler = EvChargeNotificationScheduler(center: center, userDefaults: defaults)
            _ = await scheduler.sync(siteID: forecast.siteId, forecast: forecast, now: now)
        }
        await relaunch()
        center.pendingIDs.removeAll()
        await relaunch()
        await relaunch()
        #expect(center.addedRequests.count == 1)
        await EvChargeNotificationScheduler(center: center, userDefaults: defaults).clearAllNotifications()
        await relaunch()
        #expect(center.addedRequests.count == 2)
    }
}
