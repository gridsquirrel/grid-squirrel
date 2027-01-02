import Foundation
import Observation
import PWUsageCore
@testable import PWUsageHistory
@testable import PWUsagePresentation
import Testing

@MainActor
@Suite("Charging reminder state")
struct EvChargeRemindersTests {
    @Test("A delayed scheduling result cannot overwrite a newer permission check")
    func lateStatus() async throws {
        let center = ReminderDeliverySpy()
        let suite = "pwusage.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reminders = ChargeReminderSession<EvPlanStore, EvChargeNotificationScheduler>(
            scheduler: EvChargeNotificationScheduler(center: center, userDefaults: defaults), status: .notDetermined)
        let now = EvPlanFixtures.date("2026-12-07T18:00:00Z")
        let forecast = EvPlanFixtures.reminderForecast()
        let store = EvPlanFixtures.makeStore()
        center.holdAdd = true
        let earlier = Task {
            await reminders.sync(siteID: "site-1", state: .loaded(forecast), scope: nil, store: store, now: now)
        }
        try await eventually { center.adding != nil }
        center.status = .denied
        await confirmation("The bell observes permission changes") { changed in
            _ = withObservationTracking { reminders.status } onChange: { changed() }
            await reminders.sync(siteID: "other", state: .waiting(saved: nil), scope: nil, store: store, now: now)
        }
        center.holdAdd = false
        center.adding?.resume()
        center.adding = nil
        await earlier.value
        #expect(reminders.status == .denied)
    }

    @Test("A saved plan never replaces pending reminders")
    func savedPlan() async {
        let center = ReminderDeliverySpy()
        center.pendingIDs = ["ev-charge-site-1-original"]
        let reminders = ChargeReminderSession<EvPlanStore, EvChargeNotificationScheduler>(
            scheduler: EvChargeNotificationScheduler(center: center), status: .notDetermined)
        let now = EvPlanFixtures.date("2026-12-07T18:00:00Z")
        let forecast = EvPlanFixtures.reminderForecast()
        let saved = EvPlanSnapshot(forecast: forecast, trips: [], savedAt: now)
        await reminders.sync(
            siteID: "site-1", state: .failed(saved: saved), scope: nil, store: EvPlanFixtures.makeStore(), now: now)
        #expect(center.pendingIDs == ["ev-charge-site-1-original"])
        #expect(center.addedRequests.isEmpty)
        #expect(reminders.status == .authorized)
    }
}
