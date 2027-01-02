import Foundation
import PWUsageCore

extension DashboardCoordinator: DashboardSummarySession {
    var forecastIsReady: Bool { solar.consumerConnection == .ready }

    func storeBill(_ response: MobileBillResponse, at date: Date) {
        siteStore?.storeBill(response, at: date)
    }

    func storePower(_ response: MobileLivePowerResponse, for siteID: String, at successTime: Date) {
        let persistPower = siteStore?.power(siteID: siteID) == nil || !isForeground
        siteStore?.storePower(response, at: successTime, persistToDisk: persistPower)
    }

    func suspendTeslaConnection() { batteryHoldModel.connectionRequired() }
    func restoreTeslaConnection() { batteryHoldModel.connectionRestored() }

    func applyTodayHistory(
        _ update: TodayHistoryUpdate, response: SiteTodayRefreshResponse,
        siteID: String, generation: Int, isFirstToday: Bool
    ) async {
        siteStore?.storeToday(update.snapshot, for: siteID)

        if !response.unchanged, let day = update.state.day, day.status != .missing {
            if let flowDay = EnergyFlowDay(record: day) {
                todayFlowDay = flowDay
            }
            guard await mergeTodayHistory(day, timeZone: response.timeZone, generation: generation) else {
                return
            }
        } else if isFirstToday || todayFlowDayIsFromEarlierDay {
            scheduleHistoryReadings()
        }
        if isFirstToday { loadTodayForecastIfMissing() }
    }

    private func mergeTodayHistory(_ day: SiteDayRecord, timeZone: TimeZone, generation: Int) async -> Bool {
        guard let scope = solarScope else { return true }
        let merged = (try? await history.merge(day: day, timeZone: timeZone, scope: scope)) != nil
        guard canPublishToday(generation: generation) else { return false }
        if merged, !solarAnalysis.usesServer {
            await refreshSavings()
            guard canPublishToday(generation: generation) else { return false }
        }
        return true
    }
}
