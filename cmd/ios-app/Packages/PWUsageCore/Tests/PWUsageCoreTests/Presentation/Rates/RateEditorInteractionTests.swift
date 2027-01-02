import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

@MainActor
struct RateEditorInteractionTests {
    private let state = RatePlanEditorState(mode: .add, timeZone: .gmt, currency: "USD")

    @Test func removedRowsCannotEditTheirReplacement() throws {
        state.addSeason()
        let old = try #require(state.season(at: 0))
        let period = try #require(old.activePeriodTypes.first)
        let field = RatePriceField(.buy, period: period, season: old)
        let original = field.text(in: state)
        state.removeSeason(id: old.id)
        let remaining = state.draft
        field.write("7.12345", in: state)
        state.renameSeason(id: old.id, to: "Gone")
        state.removeSeason(id: old.id)
        #expect(field.text(in: state) == original)
        #expect(state.draft == remaining)
    }

    @Test func aFieldFollowsItsSeasonWhenAnotherSeasonIsRemoved() throws {
        state.addSeason()
        let first = try #require(state.season(at: 0))
        let last = try #require(state.season(at: 1))
        let period = try #require(last.activePeriodTypes.first)
        let buy = RatePriceField(.buy, period: period, season: last)
        let sell = RatePriceField(.sell, period: period, season: last)
        state.removeSeason(id: first.id)
        buy.write("0.12345", in: state)
        sell.write("0.08", in: state)
        #expect(buy.text(in: state) == "0.12345")
        #expect(sell.text(in: state) == "0.08")
        let season = try #require(state.season(at: 0))
        #expect(season.id == last.id)
        for window in season.weekdayWindows + season.weekendWindows where window.touName == period {
            #expect(window.buyRateText == "0.12345")
            #expect(window.sellRateText == "0.08")
        }
    }

    @Test func pricePreviewIgnoresInvalidInputWithoutDiscardingIt() throws {
        let original = try #require(state.season(at: 0))
        let period = try #require(original.activePeriodTypes.first)
        let field = RatePriceField(.buy, period: period, season: original)
        field.write("oops", in: state)
        let season = try #require(state.season(at: 0))
        let summary = RateSeasonSummary(season: season)
        #expect(field.text(in: state) == "oops")
        #expect(!season.hasValidRates)
        #expect(summary.windows(for: .weekdays).allSatisfy { $0.touName != period })
        #expect(summary.weekends == "Same as weekdays")
        #expect(summary.windows(for: .weekends) == summary.windows(for: .weekdays))
    }

    @Test func seasonStepAndDragShareCalendarRules() throws {
        var feedback = RateBoundaryFeedback()
        let onlySeason = feedback.moveSeason(in: state, after: 0, month: 2)
        #expect(!onlySeason)
        state.addSeason()
        let moved = feedback.moveSeason(in: state, after: 0, month: 0)
        #expect(moved)
        let repeated = feedback.moveSeason(in: state, after: 0, month: 12)
        #expect(!repeated)
        state.stepSeasonBoundary(after: 0, by: -1)
        #expect(state.season(at: 1)?.fromMonth == 11)
        let original = state.draft
        state.stepSeasonBoundary(after: 99, by: 1)
        #expect(state.draft == original)
        for _ in 0 ..< 8 { state.addSeason() }
        #expect(!state.canAddSeason)
        #expect(state.draft.seasons.count == 6)
    }

    @Test func feedbackDistinguishesDayGroupsAndIgnoresMirroredWeekends() {
        var feedback = RateBoundaryFeedback()
        func move(_ group: ScheduleDayGroup) -> Bool {
            feedback.movePeriod(in: state, season: 0, group: group, after: 0, slot: 12)
        }
        #expect(!move(.weekends))
        #expect(move(.weekdays))
        #expect(!move(.weekdays))
        state.setSameScheduleAsWeekdays(false, seasonIndex: 0)
        #expect(move(.weekends))
        #expect(!move(.weekends))
        let missing = feedback.movePeriod(in: state, season: 0, group: .weekdays, after: 99, slot: 2)
        #expect(!missing)
    }
}
