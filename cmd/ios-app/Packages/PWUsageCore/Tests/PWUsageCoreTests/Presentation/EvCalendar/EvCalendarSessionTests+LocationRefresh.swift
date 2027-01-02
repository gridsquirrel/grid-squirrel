import Foundation
import PWUsageCore
@testable import PWUsageHistory
@testable import PWUsagePresentation
import Testing

extension EvCalendarSessionTests {
    @Test("A superseded location refresh cannot report failure during the next save")
    func overlappingLocationSyncs() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.holdForecast = true
        defer { api.releaseForecast() }
        let first = Task { await calendar.syncSavedLocation(siteID: "site-1", generation: 0) }
        try await eventually { api.forecastIsPending }
        let token = calendar.forecast.revision
        let second = Task { await calendar.syncSavedLocation(siteID: "site-1", generation: 0) }
        try await eventually { calendar.forecast.revision != token }
        api.releaseForecast()
        try await eventually { api.forcedSyncCount == 2 && api.forecastIsPending }
        #expect(!calendar.forecast.refreshFailed)
        if case .failed = calendar.forecast.state { Issue.record("The newer save is still waiting") }
        api.releaseForecast()
        await first.value
        await second.value
        #expect(calendar.forecast.live == api.forecast)
    }

    @Test("A competing refresh waits for the saved location even after the sheet closes")
    func refreshDuringLocationSave() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.holdForecast = true
        let save = Task { await calendar.syncSavedLocation(siteID: "site-1", generation: 0) }
        try await eventually { api.forecastIsPending }
        api.holdForecast = false
        save.cancel()
        let edit = Task { await calendar.refreshForecast(bypassCooldown: true) }
        do {
            defer { api.releaseForecast() }
            try await staysTrue { api.fetchCount == 1 }
        }
        await save.value
        let answered = await edit.value
        #expect(answered)
        #expect(api.fetchCount == 2)
        #expect(api.forcedSyncCount == 1)
        #expect(api.tripsFetchCount == 1)
        #expect(calendar.locationSyncRevision == 1)
    }

    @Test("Trip failure after a location change leaves the forecast retryable")
    func tripFailureAfterSave() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.trips = [EvPlanFixtures.trip("previous-location")]
        await calendar.refreshForecast()
        await calendar.refreshTripsIfNeeded(force: false)
        let scope = try #require(calendar.scope)
        try #require(calendar.store.snapshot(for: scope)?.trips.count == 1)
        api.holdForecast = true
        let save = Task { await calendar.syncSavedLocation(siteID: "site-1", generation: 0) }
        defer { api.releaseForecast() }
        try await eventually { api.forecastIsPending }
        let page = Task { await calendar.refreshTripsIfNeeded(force: false) }
        try await staysTrue { api.tripsFetchCount == 1 }
        api.tripsFailure = URLError(.timedOut)
        api.holdForecast = false
        api.releaseForecast()
        await save.value
        await page.value
        #expect(calendar.forecast.refreshFailed)
        #expect(calendar.trips.isEmpty)
        #expect(calendar.store.snapshot(for: scope)?.trips.isEmpty == true)
        #expect(calendar.locationSyncRevision == 1)
        api.tripsFailure = nil
        #expect(await calendar.syncLinkedCalendars())
        #expect(calendar.tripsAreKnown)
        #expect(!calendar.forecast.refreshFailed)
    }

    @Test("A trip mutation during the location trip read still refreshes its own snapshot",
          arguments: [true, false])
    func mutationDuringLocationTrips(newForecast: Bool) async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.trips = [EvPlanFixtures.trip("before")]
        api.holdTrips = true
        let save = Task { await calendar.syncSavedLocation(siteID: "site-1", generation: 0) }
        defer { api.releaseTrips() }
        try await eventually { api.tripsArePending }
        api.trips = [EvPlanFixtures.trip("after")]
        if newForecast {
            let newer = EvPlanFixtures.forecast(siteID: "site-1", generatedAt: "2026-12-10T03:00:00Z")
            await calendar.applyForecast(newer)
        }
        let mutation = Task { await calendar.refreshTripsIfNeeded(force: !newForecast) }
        try await staysTrue { api.tripsFetchCount == 1 }
        api.holdTrips = false
        api.releaseTrips()
        await save.value
        await mutation.value
        let scope = try #require(calendar.scope)
        #expect(api.tripsFetchCount == 2)
        #expect(!calendar.forecast.refreshFailed)
        #expect(calendar.trips.map(\.stableKey) == ["after:car-1"])
        #expect(calendar.store.snapshot(for: scope)?.trips.map(\.stableKey) == ["after:car-1"])
    }

    @Test("A location save before adding a car keeps the calendar setup guidance")
    func locationBeforeCar() async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", vehicles: [], syncStatus: "no_cars")
        await calendar.syncSavedLocation(siteID: "site-1", generation: 0)
        #expect(calendar.forecast.live?.syncStatus == "no_cars")
        #expect(!calendar.awaitingLocationForecast)
    }

    @Test("A failed location forecast cannot pair new trips with the previous forecast",
          arguments: [false, true], [false, true])
    func failedLocationForecast(force: Bool, cancelled: Bool) async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        api.trips = [EvPlanFixtures.trip("previous")]
        await calendar.refreshForecast()
        await calendar.refreshTripsIfNeeded(force: false)
        let scope = try #require(calendar.scope)
        let previous = try #require(calendar.store.snapshot(for: scope))
        api.trips = [EvPlanFixtures.trip("new")]
        api.holdForecast = true
        let save = Task { await calendar.syncSavedLocation(siteID: "site-1", generation: 0) }
        defer { api.releaseForecast() }
        try await eventually { api.forecastIsPending }
        let queued = Task { await calendar.refreshTripsIfNeeded(force: force) }
        try await staysTrue { api.tripsFetchCount == 1 }
        // An edit started before the move finishes while the new forecast is suspended.
        await calendar.applyForecast(previous.forecast)
        #expect(calendar.forecast.live == nil)
        #expect(calendar.store.snapshot(for: scope)?.trips == previous.trips)
        api.failure = cancelled ? CancellationError() : URLError(.timedOut)
        api.holdForecast = false
        api.releaseForecast()
        await save.value
        await queued.value
        await calendar.refreshTripsIfNeeded(force: true)
        #expect(api.tripsFetchCount == 1)
        #expect(!calendar.tripsAreKnown)
        #expect(calendar.trips.isEmpty)
        #expect(calendar.forecast.refreshFailed)
        #expect(calendar.forecast.live == nil)
        #expect(calendar.store.snapshot(for: scope)?.trips == previous.trips)
        await calendar.applyForecast(previous.forecast)
        #expect(calendar.forecast.live == nil)
        api.failure = nil
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", syncStatus: "fetch_failed")
        await calendar.refreshForecast()
        #expect(calendar.forecast.live == nil)
        #expect(calendar.store.snapshot(for: scope)?.trips == previous.trips)
        api.forecast = EvPlanFixtures.forecast(
            siteID: "site-1", syncStatus: force ? "ok" : nil, hasStaleTripEstimates: true)
        await calendar.refreshForecast()
        #expect(calendar.forecast.live == nil)
        #expect(calendar.store.snapshot(for: scope)?.trips == previous.trips)
        try await checkPartialRecovery(calendar)
    }

    @Test("A broken personal feed allows a verified household plan", arguments: ["http_error", "fetch_failed"])
    func recoverSharedPlan(status: String) async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        let scope = try #require(calendar.scope)
        calendar.requireFreshDistances()
        let failed = EvCalendarSubscription(
            id: "failed", siteId: "site-1", label: "Work", urlHost: "example.org",
            taggedOnly: false, maxRoundTripMiles: 300, lastStatus: "http_error")
        api.forecast = EvPlanFixtures.forecast(
            siteID: "site-1", syncStatus: status, hasStaleTripEstimates: false, subscriptions: [failed])
        await calendar.refreshForecast()
        #expect(calendar.forecast.live != nil)
        #expect(!calendar.store.needsLocationForecast(for: scope))
    }

    private func checkPartialRecovery(_ calendar: CalendarUnderTest) async throws {
        let scope = try #require(calendar.scope)
        let healthy = EvCalendarSubscription(
            id: "healthy", siteId: "site-1", label: "Trips", urlHost: "example.org",
            taggedOnly: false, maxRoundTripMiles: 300, lastParsedAt: "2026-12-10T01:00:00Z")
        let failed = EvCalendarSubscription(
            id: "failed", siteId: "site-1", label: "Work", urlHost: "example.org",
            taggedOnly: false, maxRoundTripMiles: 300, lastStatus: "http_error")
        for status in ["sync_failed", "no_home_location"] {
            api.forecast = EvPlanFixtures.forecast(
                siteID: "site-1", syncStatus: status, hasStaleTripEstimates: false, subscriptions: [failed])
            await calendar.refreshForecast()
            #expect(calendar.forecast.live == nil)
        }
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", syncStatus: "http_error", subscriptions: [failed])
        await calendar.refreshForecast()
        #expect(calendar.forecast.live == nil)
        api.forecast = EvPlanFixtures.forecast(
            siteID: "site-1", syncStatus: "http_error", hasStaleTripEstimates: false, subscriptions: [healthy, failed])
        #expect(await calendar.refreshForecast())
        await calendar.refreshTripsIfNeeded(force: false)
        #expect(calendar.trips.map(\.stableKey) == ["new:car-1"])
        #expect(calendar.store.snapshot(for: scope)?.trips.map(\.stableKey) == ["new:car-1"])
        #expect(!calendar.forecast.refreshFailed)
    }

    @Test("Relaunch after a failed move sync still requires fresh estimates", arguments: [true, false])
    func relaunchAfterMove(savedPlan: Bool) async throws {
        let calendar = EvPlanFixtures.calendar(api, now: Date.init)
        if savedPlan { await calendar.refreshForecast() }
        api.failure = URLError(.notConnectedToInternet)
        await calendar.syncSavedLocation(siteID: "site-1", generation: 0)

        let reopened = EvPlanFixtures.calendar(api, store: calendar.store, now: Date.init)
        #expect(reopened.awaitingLocationForecast)
        #expect(reopened.displayedForecast == nil)
        await reopened.refreshForecast()
        api.failure = nil
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", syncStatus: "ok", hasStaleTripEstimates: true)
        await reopened.refreshForecast()
        #expect(reopened.forecast.live == nil)
        #expect(reopened.awaitingLocationForecast)
        api.forecast = EvPlanFixtures.forecast(siteID: "site-1", hasStaleTripEstimates: false)
        await reopened.refreshForecast()
        #expect(reopened.forecast.live == api.forecast)

        let verified = EvPlanFixtures.calendar(api, store: calendar.store, now: Date.init)
        #expect(!verified.awaitingLocationForecast)
        #expect(verified.displayedForecast == api.forecast)
    }
}
