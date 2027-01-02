import Foundation
@testable import PWUsage
import PWUsageCore
import Testing

extension EvCalendarLocationTests {
    @Test("A rejected location save keeps the current plan")
    func rejectedLocation() async {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.failLocationSave(PWUsageAPIError.requestRejected(statusCode: 400, message: nil))
        let coordinator = makeCoordinator(harness)
        await coordinator.evCalendar.applyForecast(api.forecast)
        #expect(await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") == .failed)
        #expect(!coordinator.evCalendar.awaitingLocationForecast)
        #expect(coordinator.evCalendar.forecast.live == api.forecast)
    }

    @Test("A lost reply after sign-out cannot recreate a location marker")
    func lostLocationAfterSignOut() async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.pauseLocationSave()
        await harness.setupAPI.failLocationSave(URLError(.timedOut))
        let coordinator = makeCoordinator(harness)
        let scope = try #require(coordinator.solarScope)
        let save = Task { await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") }
        try await eventuallyAsync { await harness.setupAPI.count("saveLocation") == 1 }
        coordinator.authenticationInvalidated()
        await harness.setupAPI.resumeLocationSave()
        #expect(await save.value == .cancelled)
        #expect(!coordinator.evCalendar.store.needsLocationForecast(for: scope))
    }

    @Test("Returning before a location save completes refreshes the current home")
    func returnDuringLocationSave() async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.setWriteNext(try SolarSetupFixture.fetch())
        await harness.setupAPI.pauseLocationSave()
        let coordinator = makeCoordinator(harness)
        let scope = try #require(coordinator.solarScope)
        let save = Task { await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") }
        try await eventuallyAsync { await harness.setupAPI.count("saveLocation") == 1 }
        coordinator.selectSite("site-b")
        coordinator.selectSite("site-a")
        await harness.setupAPI.resumeLocationSave()
        #expect(await save.value == .cancelled)
        #expect(api.forcedSyncCount == 1)
        #expect(coordinator.evCalendar.displayedForecast == api.forecast)
        #expect(!coordinator.evCalendar.store.needsLocationForecast(for: scope))
        #expect(!coordinator.evCalendar.awaitingLocationForecast)
    }

    @Test("Location status waits for trips and never reloads a different home")
    func locationStatusWaitsForTrips() async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.setWriteNext(try SolarSetupFixture.fetch())
        let coordinator = makeCoordinator(harness)
        api.holdTrips = true
        let save = Task { await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") }
        try await eventually { api.tripsArePending }
        #expect(coordinator.evCalendar.locationSyncRevision == 0)
        let queued = Task { await coordinator.evCalendar.refreshTripsIfNeeded(force: true) }
        defer { api.releaseTrips() }
        try await staysTrue { api.tripsFetchCount == 1 }
        coordinator.selectSite("site-b")
        api.holdTrips = false
        api.releaseTrips()
        await queued.value
        #expect(api.tripsFetchCount == 1)
        let result = await save.value
        #expect(result == .cancelled)
        #expect(coordinator.evCalendar.locationSyncRevision == 0)
    }

    @Test("Rechecking the same home after network loss still requires fresh distances", arguments: [true, false])
    func reconnectAfterMove(hasOwnFeed: Bool) async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.setWriteNext(try SolarSetupFixture.fetch())
        let coordinator = makeCoordinator(harness)
        api.trips = [EvPlanFixtures.trip("previous")]
        await coordinator.evCalendar.refreshForecast()
        await coordinator.evCalendar.refreshTripsIfNeeded(force: false)
        let scope = try #require(coordinator.solarScope)
        let previous = try #require(coordinator.evCalendar.store.snapshot(for: scope))
        api.failure = URLError(.notConnectedToInternet)
        #expect(await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") == .shared)
        coordinator.launchSiteCheckFailed()

        api.failure = nil
        api.forecast = EvPlanFixtures.forecast(
            siteID: "site-a", syncStatus: hasOwnFeed ? "ok" : nil, hasStaleTripEstimates: true)
        let before = api.fetchCount
        coordinator.authenticationRestored()
        try await eventually { api.fetchCount > before && coordinator.evCalendar.forecast.task == nil }
        #expect(coordinator.evCalendar.forecast.live == nil)
        #expect(coordinator.evCalendar.store.snapshot(for: scope)?.trips == previous.trips)
        api.forecast = EvPlanFixtures.forecast(siteID: "site-a", hasStaleTripEstimates: false)
        #expect(await coordinator.evCalendar.refreshForecast())
        #expect(coordinator.evCalendar.forecast.live == api.forecast)
        #expect(!coordinator.evCalendar.awaitingLocationForecast)
    }

    @Test("A pending location check belongs only to the current session and home", arguments: [true, false])
    func endLocationCheck(signOut: Bool) async {
        let coordinator = makeCoordinator(await AutomaticForecastHarness(seedDetected: false))
        coordinator.evCalendar.requireFreshDistances()
        if signOut { coordinator.authenticationInvalidated() } else { coordinator.selectSite("site-b") }
        #expect(!coordinator.evCalendar.awaitingLocationForecast)
    }
}
