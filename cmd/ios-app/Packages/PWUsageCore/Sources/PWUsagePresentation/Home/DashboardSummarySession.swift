import Foundation
import PWUsageCore

/// Runs live power, history and bill requests against one selected site.
/// The host owns persistence, derived projections and account or command effects.
@MainActor
protocol DashboardSummarySession: DashboardRefreshSession {
    var api: any MobileDashboardDataAPI { get }
    var selectedSiteID: String { get }
    var livePowerRefresh: LivePowerRefresh { get }
    var historyRefresh: TodayHistoryRefresh { get }
    var billSuccessGeneration: Int { get set }
    var forecastIsReady: Bool { get }
    var livePowerNeedsConnection: Bool { get set }
    var requiresTeslaReconnect: Bool { get set }
    var requiresTeslaCommandReauthorization: Bool { get }

    func authenticationInvalidated()
    func suspendTeslaConnection()
    func restoreTeslaConnection()
    func storePower(_ response: MobileLivePowerResponse, for siteID: String, at successTime: Date)
    func storeBill(_ response: MobileBillResponse, at date: Date)
    func refreshFlowConsumers(for response: MobileBillResponse, generation: Int) async
    func applyTodayHistory(
        _ update: TodayHistoryUpdate, response: SiteTodayRefreshResponse,
        siteID: String, generation: Int, isFirstToday: Bool
    ) async
}

extension DashboardSummarySession {
    func handle(_ error: Error, generation: Int, endpoint: Endpoint) {
        guard generation == siteGeneration else { return }
        if error as? PWUsageAPIError == .signInRequired {
            authenticationInvalidated()
            return
        }
        if error as? PWUsageAPIError == .requestRejected(statusCode: 409, message: "TESLA_CONNECTION_REQUIRED") {
            if endpoint == .power { livePowerNeedsConnection = true }
            requiresTeslaReconnect = true
            suspendTeslaConnection()
        }
        switch endpoint {
        case .today:
            today.isUnavailable = true
        case .bill:
            bill.isUnavailable = true
        case .power:
            power.isUnavailable = true
        case .tariffs:
            tariffs.isUnavailable = true
        }
        markWaitFailed(endpoint)
    }

    func teslaConnectionRestored() {
        guard !livePowerNeedsConnection, !requiresTeslaCommandReauthorization else { return }
        if requiresTeslaReconnect { restoreTeslaConnection() }
        requiresTeslaReconnect = false
    }
}
