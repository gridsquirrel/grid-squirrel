import Foundation
import PWUsageCore
@testable import PWUsageHistory
@testable import PWUsagePresentation
import Testing

extension EvCalendarSessionTests {
    @Test("An older forecast cannot replace an ignored place change")
    func ignoredPlaceSupersedesForecast() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        let scope = try #require(calendar.scope)
        api.holdForecast = true
        let read = Task { await calendar.refreshForecast() }
        defer { api.releaseForecast() }
        try await eventually { api.forecastIsPending }
        api.holdForecast = false
        api.ignoredPlaceTrips = [EvPlanFixtures.trip("remaining")]
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", generatedAt: "2026-12-10T05:00:00Z")
        api.settings.ignored = [.init(id: 1, label: "Office", createdAt: "2026-12-01T00:00:00Z")]
        let model = calendar.makeSettingsModel(siteID: "site-1", generation: 0)
        await model.load()
        await model.removeIgnoredPlace(1)
        api.releaseForecast()
        #expect(await read.value == false)
        #expect(calendar.forecast.live == api.forecast)
        let saved = try #require(calendar.store.snapshot(for: scope))
        #expect(saved.forecast == api.forecast)
        #expect(saved.trips.map(\.stableKey) == ["remaining:car-1"])
    }

    @Test("Ignoring a place saves the returned trips with the forecast and supersedes an older read")
    func ignoredPlaceSnapshot() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        let scope = try #require(calendar.scope)
        api.trips = [EvPlanFixtures.trip("before")]
        await calendar.applyForecast(api.forecast)
        await calendar.refreshTripsIfNeeded(force: true)
        #expect(calendar.store.snapshot(for: scope)?.trips.count == 1)
        api.holdTrips = true
        let pending = Task { await calendar.refreshTripsIfNeeded(force: true) }
        defer { api.releaseTrips() }
        try await eventually { api.tripsArePending }
        api.settings.ignored = [.init(id: 1, label: "Office", createdAt: "2026-12-01T00:00:00Z")]
        let model = calendar.makeSettingsModel(siteID: "site-1", generation: 0)
        await model.load()
        await model.removeIgnoredPlace(1)
        api.releaseTrips()
        await pending.value
        #expect(calendar.trips.isEmpty)
        #expect(calendar.store.snapshot(for: scope)?.trips.isEmpty == true)
    }

    @Test("A dismissal sent before moving cannot replace the new plan or its saved copy")
    func delayedDismissal() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.holdDismissal = true
        let dismissal = Task { await calendar.dismissCharge(chargeEndedAt: "2026-12-10T00:00:00Z") }
        try await eventually { api.pendingDismissal != nil }
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", generatedAt: "2026-12-10T03:00:00Z")
        await calendar.syncSavedLocation(siteID: "site-1", generation: 0)
        api.pendingDismissal?.resume()
        await dismissal.value
        let scope = try #require(calendar.scope)
        #expect(calendar.forecast.live == api.forecast)
        #expect(calendar.store.snapshot(for: scope)?.forecast == api.forecast)
    }

    @Test("A charge change committed after moving refreshes the live and saved plan", arguments: [true, false])
    func chargeCommittedAfterMove(confirm: Bool) async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.holdChargeCommit = true
        let change = Task {
            let ended = "2026-12-10T00:00:00Z"
            if confirm {
                await calendar.confirmCharge(vehicleJobID: "car-1", socPct: 75, chargeEndedAt: ended)
            } else {
                await calendar.dismissCharge(chargeEndedAt: ended)
            }
        }
        try await eventually { api.pendingChargeCommit != nil }
        await calendar.syncSavedLocation(siteID: "site-1", generation: 0)
        let reads = api.fetchCount
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", generatedAt: "2026-12-10T05:00:00Z")
        api.pendingChargeCommit?.resume()
        await change.value
        #expect(api.fetchCount == reads + 1)
        let scope = try #require(calendar.scope)
        #expect(calendar.forecast.live == api.forecast)
        #expect(calendar.store.snapshot(for: scope)?.forecast == api.forecast)
    }

    @Test("A stale snapshot saved by an earlier version stays hidden on launch")
    func staleSavedPlan() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        let scope = try #require(calendar.scope)
        let stale = EvPlanFixtures.forecast(siteID: "site-1", hasStaleTripEstimates: true)
        try calendar.store.save(
            EvPlanSnapshot(forecast: stale, trips: [], savedAt: Date()), for: scope)
        calendar.restorePlan()
        #expect(calendar.displayedForecast == nil)
        #expect(calendar.awaitingLocationForecast)
    }

    @Test("A second phone withholds stale household plans until a fresh read", arguments: [true, false])
    func staleSharedPlan(mutation: Bool) async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        let scope = try #require(calendar.scope)
        await calendar.refreshForecast()
        let previous = try #require(calendar.store.snapshot(for: scope))
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", hasStaleTripEstimates: true)
        if mutation {
            await calendar.dismissCharge(chargeEndedAt: "2026-12-10T00:00:00Z")
        } else {
            await calendar.refreshForecast(bypassCooldown: true)
        }
        #expect(calendar.displayedForecast == nil)
        #expect(calendar.forecast.refreshFailed)
        #expect(calendar.store.snapshot(for: scope) == previous)
        let reopened = EvPlanFixtures.calendar(api, store: calendar.store, now: Date.init)
        #expect(reopened.displayedForecast == nil)
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", hasStaleTripEstimates: false)
        await reopened.refreshForecast()
        #expect(reopened.forecast.live == api.forecast)
        #expect(!reopened.store.needsLocationForecast(for: scope))
    }

    @Test("A charge committed during a failed move’s retry supersedes the pending read", arguments: [true, false])
    func chargeDuringRetry(confirm: Bool) async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.failure = URLError(.notConnectedToInternet)
        await calendar.syncSavedLocation(siteID: "site-1", generation: 0)
        api.failure = nil
        api.holdForecast = true
        let retry = Task { await calendar.refreshForecast() }
        try await eventually { api.forecastIsPending }
        api.holdForecast = false
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", generatedAt: "2026-12-10T05:00:00Z")
        let ended = "2026-12-10T00:00:00Z"
        if confirm {
            await calendar.confirmCharge(vehicleJobID: "car-1", socPct: 75, chargeEndedAt: ended)
        } else {
            await calendar.dismissCharge(chargeEndedAt: ended)
        }
        api.releaseForecast()
        _ = await retry.value
        let scope = try #require(calendar.scope)
        #expect(calendar.forecast.live == api.forecast)
        #expect(calendar.store.snapshot(for: scope)?.forecast == api.forecast)
    }
}
