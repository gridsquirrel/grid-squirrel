import Foundation
import PWUsageCore

/// A field can deliver one final edit after its row disappears. Bind it to the season
/// that created it, even if another season has since taken its position.
struct RatePriceField {
    enum Side { case buy, sell }

    let seasonID: UUID
    let period: TariffPeriodName
    let side: Side
    private let fallback: String

    init(_ side: Side, period: TariffPeriodName, season: SeasonDraft) {
        self.side = side
        self.period = period
        seasonID = season.id
        let sample = season.sampleWindow(for: period)
        fallback = (side == .buy ? sample?.buyRateText : sample?.sellRateText) ?? "0.00"
    }

    @MainActor
    func text(in state: RatePlanEditorState) -> String {
        guard let season = state.draft.seasons.first(where: { $0.id == seasonID }),
              let window = season.sampleWindow(for: period) else { return fallback }
        return side == .buy ? window.buyRateText : window.sellRateText
    }

    @MainActor
    func write(_ text: String, in state: RatePlanEditorState) {
        guard let index = state.draft.seasons.firstIndex(where: { $0.id == seasonID }),
              state.draft.seasons[index].activePeriodTypes.contains(period) else { return }
        switch side {
        case .buy: state.updateRate(seasonIndex: index, touName: period, buyRateText: text)
        case .sell: state.updateRate(seasonIndex: index, touName: period, sellRateText: text)
        }
    }
}

struct RateSeasonSummary {
    let season: SeasonDraft

    var months: String {
        RatePlanTimelineFormatting.seasonMonthLabel(fromMonth: season.fromMonth, toMonth: season.toMonth)
    }

    var weekdays: String { "\(season.weekdayWindows.count) rate periods" }
    var weekends: String {
        season.sameScheduleAsWeekdays ? "Same as weekdays" : "\(season.weekendWindows.count) rate periods"
    }

    var pricing: String { "\(season.activePeriodTypes.count) rate tiers" }

    func windows(for group: ScheduleDayGroup) -> [TimePeriodWindowInput] {
        RateScheduleTrack(season: season, group: group).windows.compactMap { $0.toInput() }
    }
}

/// Each editor owns its feedback history. Moving a different boundary to the same
/// position is a new interaction, even when the snapped slot number is identical.
struct RateBoundaryFeedback {
    private struct Snap: Equatable {
        let id: UUID
        let group: ScheduleDayGroup?
        let position: Int
    }

    private var last: Snap?

    private mutating func changed(_ snap: Snap) -> Bool {
        defer { last = snap }
        return last != snap
    }

    @MainActor
    mutating func moveSeason(in state: RatePlanEditorState, after index: Int, month: Int) -> Bool {
        guard state.hasSeasonBoundaries, let season = state.season(at: index) else { return false }
        let normalized = state.moveSeasonBoundary(after: index, month: month)
        return changed(Snap(id: season.id, group: nil, position: normalized))
    }

    @MainActor
    mutating func movePeriod(in state: RatePlanEditorState, season index: Int, group: ScheduleDayGroup,
                             after period: Int, slot: Int) -> Bool {
        guard let season = state.season(at: index) else { return false }
        let track = RateScheduleTrack(season: season, group: group)
        guard track.canMove(period) else { return false }
        state.apply(.moveBoundary(after: period, slot: slot), season: index, group: group)
        return changed(Snap(id: track.windows[period].id, group: group, position: slot))
    }
}
