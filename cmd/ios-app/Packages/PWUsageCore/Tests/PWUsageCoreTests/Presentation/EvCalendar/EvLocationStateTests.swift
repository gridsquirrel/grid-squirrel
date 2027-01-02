import Foundation
import Observation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

@MainActor
struct EvLocationStateTests {
    @Test func settingsOnlyObserveCompletedTripSyncs() throws {
        let calendar = EvPlanFixtures.calendar(nil, now: Date.init)
        _ = withObservationTracking { calendar.locationSyncRevision } onChange: {
            Issue.record("Settings invalidated before the trip sync completed")
        }
        try calendar.locationState.validate(EvPlanFixtures.forecast(), siteID: "site-1")
        calendar.locationState.restore(pending: true)
        try calendar.locationState.validate(EvPlanFixtures.forecast(), siteID: "site-1")
    }

    @Test func failedValidationAndTripCompletionLeaveDistanceObserversAlone() {
        let calendar = EvPlanFixtures.calendar(nil, now: Date.init)
        calendar.locationState.restore(pending: true)
        _ = withObservationTracking {
            (calendar.awaitingLocationForecast, calendar.locationRevision)
        } onChange: {
            Issue.record("Distance state changed without a verified forecast")
        }
        calendar.locationState.restore(pending: true)
        #expect(throws: URLError(.cannotLoadFromNetwork)) {
            try calendar.locationState.validate(EvPlanFixtures.forecast(syncStatus: "sync_failed"), siteID: "site-1")
        }
        calendar.locationState.finishTripSync()
    }

    @Test func tripCompletionNotifiesSettings() async {
        let calendar = EvPlanFixtures.calendar(nil, now: Date.init)
        await confirmation("Settings can reload after trips settle") { changed in
            _ = withObservationTracking { calendar.locationSyncRevision } onChange: { changed() }
            calendar.locationState.finishTripSync()
        }
    }

    @Test func forecastAndTripCompletionHaveSeparateRevisions() throws {
        let state = EvLocationState()
        let previous = state.revision
        #expect(state.acceptsMutation(startedAt: previous))
        state.restore(pending: true)
        #expect(!state.acceptsMutation(startedAt: previous))
        try state.validate(EvPlanFixtures.forecast(), siteID: "site-1")
        #expect(!state.acceptsMutation(startedAt: previous))
        #expect(state.acceptsMutation(startedAt: state.revision))
        #expect(state.syncRevision == 0)
        state.finishTripSync()
        #expect(state.syncRevision == 1)
        try state.validate(EvPlanFixtures.forecast(), siteID: "site-1")
        #expect(state.revision == previous + 1)
    }

    @Test(arguments: [true, false])
    func wrongHomeCannotAdvanceValidation(pending: Bool) {
        let state = EvLocationState()
        state.restore(pending: pending)
        #expect(throws: PWUsageAPIError.invalidResponse) {
            try state.validate(EvPlanFixtures.forecast(), siteID: "other")
        }
        #expect(state.pending == pending)
        #expect(state.revision == 0)
    }

    @Test(arguments: [true, false], [nil, true, false] as [Bool?])
    func unfamiliarStatusNeedsParsedFeedAndVerifiedDistances(parsed: Bool, stale: Bool?) {
        let state = EvLocationState()
        state.restore(pending: true)
        let feed = EvCalendarSubscription(
            id: "one", siteId: "site-1", label: "Home", urlHost: "example.org",
            taggedOnly: false, maxRoundTripMiles: 300, lastParsedAt: parsed ? "2026-12-10T01:00:00Z" : nil)
        let forecast = EvPlanFixtures.forecast(
            syncStatus: "unknown", hasStaleTripEstimates: stale, subscriptions: [feed])
        if parsed, stale == false {
            #expect(throws: Never.self) { try state.validate(forecast, siteID: "site-1") }
            #expect(!state.pending)
        } else {
            #expect(throws: URLError(.cannotLoadFromNetwork)) {
                try state.validate(forecast, siteID: "site-1")
            }
            #expect(state.pending)
            #expect(state.revision == 0)
        }
    }
}
