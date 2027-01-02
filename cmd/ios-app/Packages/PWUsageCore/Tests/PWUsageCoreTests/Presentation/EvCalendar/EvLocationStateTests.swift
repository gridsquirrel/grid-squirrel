import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

struct EvLocationStateTests {
    @Test func forecastAndTripCompletionHaveSeparateRevisions() throws {
        var state = EvLocationState()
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
        var state = EvLocationState()
        state.restore(pending: pending)
        #expect(throws: PWUsageAPIError.invalidResponse) {
            try state.validate(EvPlanFixtures.forecast(), siteID: "other")
        }
        #expect(state.pending == pending)
        #expect(state.revision == 0)
    }

    @Test(arguments: [true, false], [nil, true, false] as [Bool?])
    func unfamiliarStatusNeedsParsedFeedAndVerifiedDistances(parsed: Bool, stale: Bool?) {
        var state = EvLocationState()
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
