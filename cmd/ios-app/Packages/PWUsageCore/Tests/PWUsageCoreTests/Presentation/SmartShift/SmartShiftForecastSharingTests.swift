import Foundation
@testable import PWUsagePresentation
import Testing

@MainActor
struct SmartShiftForecastSharingTests {
    @Test("A second non-forced EV forecast request joins the in-flight one instead of restarting it")
    func secondNonForcedForecastJoinsInFlight() async throws {
        let api = EvCalendarCoordinatorAPIStub(forecast: EvPlanFixtures.forecast())
        api.holdForecast = true
        let calendar = EvPlanFixtures.calendar(api, now: { EvPlanFixtures.date("2026-12-10T02:00:00Z") })

        let first = Task { await calendar.refreshForecast() }
        try await eventually { api.forecastIsPending }
        #expect(api.fetchCount == 1)

        let second = Task { await calendar.refreshForecast() }
        try await staysTrue(for: .milliseconds(60)) { api.fetchCount == 1 }

        api.releaseForecast()
        let firstAnswered = await first.value
        let secondAnswered = await second.value

        #expect(firstAnswered)
        #expect(secondAnswered)
        #expect(api.fetchCount == 1)
        #expect(calendar.forecast.state == .loaded(api.forecast))
    }

    @Test("Cancelling the first caller still publishes the EV forecast for a joining caller")
    func cancelledFirstCallerStillPublishesForJoiningCaller() async throws {
        let api = EvCalendarCoordinatorAPIStub(forecast: EvPlanFixtures.forecast())
        api.holdForecast = true
        let calendar = EvPlanFixtures.calendar(api, now: { EvPlanFixtures.date("2026-12-10T02:00:00Z") })

        let first = Task { await calendar.refreshForecast() }
        try await eventually { api.forecastIsPending }

        first.cancel()
        let second = Task { await calendar.refreshForecast() }
        try await staysTrue(for: .milliseconds(60)) { api.fetchCount == 1 }

        api.releaseForecast()
        let firstAnswered = await first.value
        let secondAnswered = await second.value

        #expect(!firstAnswered)
        #expect(secondAnswered)
        #expect(api.fetchCount == 1)
        #expect(calendar.forecast.state == .loaded(api.forecast))
    }
}
