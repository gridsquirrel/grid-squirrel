import PWUsageCore
@testable import PWUsagePresentation
import Testing

extension EvSessionExpiryTests {
    @Test("The plan is fetched only after the car's write has been answered")
    func refreshWaitsForTheHeldWrite() async throws {
        let clock = Clock("2026-12-10T02:00:00Z")
        let api = EvCalendarCoordinatorAPIStub(forecast: made("2099-01-01T06:00:00Z"))
        let calendar = makeCalendar(api, clock: clock)
        let jobs = await JobsStoreFixture()
        let store = jobs.store
        await jobs.transport.holdNextSend()
        try store.updateCarCharge(id: "car", current: 55, target: nil)
        let refresh = Task { await calendar.refreshForecast(afterJobEditsIn: store, siteID: "site-1") }
        await jobs.transport.waitForSends(1)
        // The plan must not be fetched while the write is still on its way.
        try await staysTrue { api.fetchCount == 0 }
        await jobs.transport.releaseHeldSend()
        await refresh.value
        #expect(api.fetchCount == 1)
    }

    @Test("A home switched while the write was held is not fetched for")
    func refreshSkipsAHomeSwitchedAway() async throws {
        let clock = Clock("2026-12-10T02:00:00Z")
        let api = EvCalendarCoordinatorAPIStub(forecast: made(nil))
        let calendar = makeCalendar(api, clock: clock)
        let jobs = await JobsStoreFixture()
        let store = jobs.store
        await jobs.transport.holdNextSend()
        try store.updateCarCharge(id: "car", current: 55, target: nil)
        let refresh = Task { await calendar.refreshForecast(afterJobEditsIn: store, siteID: "site-1") }
        await jobs.transport.waitForSends(1)
        calendar.sessionChanged(siteID: "site-2", generation: 1)
        await jobs.transport.releaseHeldSend()
        await refresh.value
        #expect(api.fetchCount == 0)
    }
}
