import Foundation
@testable import PWUsage
import PWUsageCore
import Testing

extension EvCalendarLocationTests {
    @Test("A single lost reply refreshes the editor, dashboard and saved plan without resending")
    func singleLostTripEdit() async throws {
        let coordinator = makeCoordinator(await AutomaticForecastHarness(seedDetected: false))
        let scope = try #require(coordinator.solarScope)
        api.trips = [EvPlanFixtures.trip("before")]
        await coordinator.evCalendar.applyForecast(api.forecast)
        await coordinator.evCalendar.refreshTripsIfNeeded(force: true)
        let editor = TripsAPIStub()
        editor.trips = api.trips
        let model = EvTripsPresentation(
            calendar: coordinator.evCalendar, siteID: "site-a", jobID: "car-1", api: editor).model
        await model.reload()
        editor.holdMutations = true
        defer { editor.releaseMutations() }
        model.ignorePlace(try #require(model.trips.first))
        try await eventually { editor.heldCount == 1 }
        api.forecast = EvPlanFixtures.forecast(siteID: "site-a", generatedAt: "2026-12-10T05:00:00Z")
        api.trips = [EvPlanFixtures.trip("after")]
        editor.trips = api.trips
        editor.mutationFailure = URLError(.networkConnectionLost)
        editor.releaseMutations()
        await model.waitUntilIdle()
        try await eventually { coordinator.evCalendar.forecast.live == self.api.forecast }
        #expect(editor.calls.count == 1)
        #expect(model.trips.map(\.stableKey) == ["after:car-1"])
        #expect(coordinator.evCalendar.trips.map(\.stableKey) == ["after:car-1"])
        #expect(coordinator.evCalendar.store.snapshot(for: scope)?.trips.map(\.stableKey) == ["after:car-1"])
    }

    @Test("The Trips editor saves matching trips even when a later read fails")
    func tripsEditorSnapshot() async throws {
        let coordinator = makeCoordinator(await AutomaticForecastHarness(seedDetected: false))
        let scope = try #require(coordinator.solarScope)
        api.trips = [EvPlanFixtures.trip("before")]
        await coordinator.evCalendar.applyForecast(api.forecast)
        await coordinator.evCalendar.refreshTripsIfNeeded(force: true)
        let model = EvTripsPresentation(
            calendar: coordinator.evCalendar, siteID: "site-a", jobID: "car-1", api: api).model
        await model.reload()
        let trip = try #require(model.trips.first)
        api.trips = [EvPlanFixtures.trip("after")]
        api.forecast = EvPlanFixtures.forecast(siteID: "site-a", generatedAt: "2026-12-10T05:00:00Z")
        api.tripsFailure = URLError(.notConnectedToInternet)
        model.ignorePlace(trip)
        await model.waitUntilIdle()
        try await eventually { coordinator.evCalendar.forecast.live == self.api.forecast }
        await coordinator.evCalendar.refreshTripsIfNeeded(force: true)
        #expect(coordinator.evCalendar.trips.map(\.stableKey) == ["after:car-1"])
        #expect(coordinator.evCalendar.store.snapshot(for: scope)?.trips.map(\.stableKey) == ["after:car-1"])
    }

    @Test("A trip editor kept open across a move reloads the committed change")
    func editorAfterMove() async throws {
        let harness = await AutomaticForecastHarness(seedDetected: false)
        await harness.setupAPI.setWriteNext(try SolarSetupFixture.fetch())
        let coordinator = makeCoordinator(harness)
        let revision = coordinator.evCalendar.locationRevision
        let original = api.forecast
        #expect(await coordinator.saveHomeLocation(location, confirmedSiteID: "site-a") == .shared)
        api.forecast = EvPlanFixtures.forecast(siteID: "site-a", generatedAt: "2026-12-10T04:00:00Z")
        await coordinator.evCalendar.applyMutationForecast(
            original, generation: coordinator.siteGeneration, revision: revision)
        #expect(coordinator.evCalendar.forecast.live == api.forecast)
    }

    @Test("A move retires the editor but still reconciles a lost write",
          arguments: [true, false], [true, false])
    func lostEditAcrossMove(previousSuccess: Bool, duringReload: Bool) async throws {
        let coordinator = makeCoordinator(await AutomaticForecastHarness(seedDetected: false))
        coordinator.evCalendar.restorePlan()
        let scope = try #require(coordinator.solarScope)
        let editor = TripsAPIStub()
        editor.trips = ["first", "second", "queued"].map { EvPlanFixtures.trip($0) }
        let model = EvTripsPresentation(
            calendar: coordinator.evCalendar, siteID: "site-a", jobID: "car-1", api: editor).model
        await model.reload()
        try #require(model.trips.count == 3)
        editor.holdMutations = true
        defer {
            editor.releaseMutations()
            editor.releaseFetches()
        }
        if previousSuccess { model.ignorePlace(model.trips[0]) }
        model.ignorePlace(model.trips[1])
        model.ignorePlace(model.trips[2])
        try await eventually { editor.heldCount == 1 }
        if previousSuccess {
            editor.releaseMutations()
            try await eventually { editor.calls.count == 2 && editor.heldCount == 1 }
        }
        editor.mutationFailure = URLError(.networkConnectionLost)
        if duringReload {
            editor.holdFetch = true
            editor.releaseMutations()
            try await eventually { editor.heldFetchCount == 1 }
        }
        await coordinator.evCalendar.applyForecast(
            EvPlanFixtures.forecast(siteID: "site-a", hasStaleTripEstimates: true))
        #expect(await coordinator.evCalendar.refreshForecast(bypassCooldown: true))
        api.forecast = EvPlanFixtures.forecast(siteID: "site-a", generatedAt: "2026-12-10T07:00:00Z")
        api.trips = [EvPlanFixtures.trip("committed")]
        editor.releaseMutations()
        editor.releaseFetches()
        await model.waitUntilIdle()
        #expect(!model.isCurrent())
        try #require(model.trips.isEmpty)
        #expect(editor.calls.count == (previousSuccess ? 2 : 1))
        try await eventually { coordinator.evCalendar.forecast.live == self.api.forecast }
        #expect(coordinator.evCalendar.trips.map(\.stableKey) == ["committed:car-1"])
        #expect(coordinator.evCalendar.store.snapshot(for: scope)?.trips.map(\.stableKey) == ["committed:car-1"])
    }

    @Test("A stale trip mutation retires the open editor and rejects its delayed reload")
    func staleEditorMutation() async throws {
        let coordinator = makeCoordinator(await AutomaticForecastHarness(seedDetected: false))
        await coordinator.evCalendar.applyForecast(api.forecast)
        api.trips = [EvPlanFixtures.trip("old"), EvPlanFixtures.trip("queued")]
        let sheet = EvTripsPresentation(calendar: coordinator.evCalendar, siteID: "site-a", jobID: "car-1", api: api)
        let model = sheet.model
        await model.reload()
        api.holdTrips = true
        defer { api.releaseTrips() }
        let delayed = Task { await model.reload() }
        try await eventually { api.tripsArePending }
        api.forecast = EvPlanFixtures.forecast(siteID: "site-a", hasStaleTripEstimates: true)
        model.ignorePlace(model.trips[0])
        model.ignorePlace(model.trips[1])
        await model.waitUntilIdle()
        #expect(api.ignoreTripCount == 1)
        #expect(model.trips.isEmpty)
        api.releaseTrips()
        await delayed.value
        #expect(model.trips.isEmpty)
        #expect(!model.isCurrent())
        try await eventually { coordinator.evCalendar.awaitingLocationForecast }
        sheet.resumeIfVerified()
        #expect(sheet.model === model)
    }

    @Test("An open editor cannot reuse distances after another device moves home")
    func editorAcrossMove() async throws {
        let coordinator = makeCoordinator(await AutomaticForecastHarness(seedDetected: false))
        api.trips = [EvPlanFixtures.trip("old")]
        let sheet = EvTripsPresentation(calendar: coordinator.evCalendar, siteID: "site-a", jobID: "car-1", api: api)
        let model = sheet.model
        await model.reload()
        let trip = try #require(model.trips.first)
        await coordinator.evCalendar.applyForecast(
            EvPlanFixtures.forecast(siteID: "site-a", hasStaleTripEstimates: true))
        #expect(!model.isCurrent())
        model.ignorePlace(trip)
        await model.waitUntilIdle()
        #expect(api.ignoreTripCount == 0)
        api.trips = [EvPlanFixtures.trip("new")]
        await coordinator.evCalendar.refreshForecast(bypassCooldown: true)
        #expect(!model.isCurrent())
        let fresh = EvTripsPresentation(calendar: coordinator.evCalendar, siteID: "site-a", jobID: "car-1", api: api)
        await fresh.model.reload()
        #expect(fresh.model.trips.map(\.stableKey) == ["new:car-1"])
    }
}

extension EvMapStopsCoordinatorTests {
    @Test("Missing mutation forecasts keep the last complete plan while refreshing", arguments: [true, false])
    func missingEditorForecast(fail: Bool) async throws {
        let (coordinator, api) = await makeReady()
        await coordinator.evCalendar.refreshMapStopsIfNeeded(force: false)
        let scope = try #require(coordinator.solarScope)
        let saved = try #require(coordinator.evCalendar.store.snapshot(for: scope))
        api.forecast = EvPlanFixtures.forecast(generatedAt: "2026-12-10T02:01:00Z")
        api.trips = [EvPlanFixtures.trip("b")]
        api.holdTrips = true
        defer { api.releaseTrips() }
        let refresh = Task { await coordinator.evCalendar.refreshAfterTripEdit() }
        try await eventually { api.tripsArePending }
        #expect(coordinator.evCalendar.mapStops != nil)
        #expect(coordinator.evCalendar.trips.count == 2)
        #expect(coordinator.evCalendar.store.snapshot(for: scope)?.forecast == saved.forecast)
        if fail { api.tripsFailure = URLError(.networkConnectionLost) }
        api.releaseTrips()
        await refresh.value
        #expect(coordinator.evCalendar.mapStops != nil)
        #expect(coordinator.evCalendar.forecast.refreshFailed == fail)
        let updated = try #require(coordinator.evCalendar.store.snapshot(for: scope))
        #expect(updated.forecast == (fail ? saved.forecast : api.forecast))
        #expect(updated.trips.map(\.stableKey) == (fail ? ["a:car-1", "b:car-1"] : ["b:car-1"]))
    }
}
