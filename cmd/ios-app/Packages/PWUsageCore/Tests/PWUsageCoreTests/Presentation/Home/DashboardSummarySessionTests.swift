import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

@MainActor
@Suite(.serialized)
struct DashboardSummarySessionTests {
    final class Session: DashboardSummarySession, DashboardLifecycle {
        let api: any MobileDashboardDataAPI
        let selectedSiteID = "site-1"
        let scheduler = DashboardRefreshScheduler()
        let timerInterval: Duration?
        let now: () -> Date
        let cadenceNow: () -> ContinuousClock.Instant
        let livePowerRefresh: LivePowerRefresh
        var historyRefresh = TodayHistoryRefresh()
        var today = DashboardEndpointState<SiteTodayState>()
        var power = DashboardEndpointState<MobileLivePowerResponse>()
        var bill = DashboardEndpointState<MobileBillResponse>()
        var tariffs = DashboardEndpointState<SiteTariffsTimelineResponse>()
        var canFetchTariffs = false
        var activeTariffTimeline: SiteTariffsTimelineResponse?
        var siteGeneration = 0
        var isForeground = false
        var canRequestAccountData: Bool { sessionVerified && !requiresSignIn }
        var sessionVerified = true
        var requiresSignIn = false
        var sceneIsActive = false
        var leftForegroundAt: Date?
        var livePowerIsVisible: Bool { livePowerRefresh.isVisible }
        var usesServerAnalysis = false
        var requiresTeslaReconnect = false
        var livePowerNeedsConnection = false
        var requiresTeslaCommandReauthorization = false
        var launchSiteCheckHasFailed = false
        var refreshSettled = false
        var billSuccessGeneration = 0
        var forecastIsReady = false
        var todayEnergyDataThrough: Date? {
            today.response?.day.map(TodayEnergySummary.init(day:))?.energyDataThrough
        }

        init(api: any MobileDashboardDataAPI, clock: DashboardTestClock = DashboardTestClock(),
             now: (() -> Date)? = nil, timerInterval: Duration? = nil) {
            self.api = api
            self.timerInterval = timerInterval
            self.now = now ?? { clock.now }
            cadenceNow = { clock.monotonicNow }
            livePowerRefresh = LivePowerRefresh(api: api, scheduler: scheduler, cadenceNow: cadenceNow)
        }

        var effects: [String] = []
        func authenticationInvalidated() { effects.append("invalidate") }
        func suspendTeslaConnection() { effects.append("suspend") }
        func restoreTeslaConnection() { effects.append("restore") }
        func storePower(_: MobileLivePowerResponse, for _: String, at _: Date) { effects.append("power") }
        func storeBill(_: MobileBillResponse, at _: Date) { effects.append("bill") }
        func refreshFlowConsumers(for _: MobileBillResponse, generation _: Int) async { effects.append("flows") }
        func applyTodayHistory(
            _: TodayHistoryUpdate, response _: SiteTodayRefreshResponse,
            siteID _: String, generation _: Int, isFirstToday _: Bool
        ) async { effects.append("today") }

        func revalidateTariffTimeline() async throws -> SiteTariffsTimelineResponse? { nil }
        func leaveBatteryScreen() {}
        func persistBackgroundReadings() {}
        func syncDashboardReminders() async {}
        func refreshServerAnalysis() async {}
        func restoreAnalysisScope() {}
        func selectWidgetHome() {}
        func suspendBatteryCommands() {}
        func endSiteRequests() {
            siteGeneration += 1
            scheduler.reset()
        }
        func cancelSitePlanning() {}
        func settleOfflinePlanning() {}
        func resumeDeferredForecast() {}
        func resumeSiteCommands() {}
        func restartSitePlanning() {}
    }

    @Test func retiredHistoryDoesNotPublishOrStartBilling() async {
        let api = DashboardAPISpy()
        api.holdToday = true
        let session = Session(api: api)
        let pull = Task { await session.refreshAll(trigger: .userGesture) }
        await api.waitUntilTodayRequestStarts()
        session.siteGeneration += 1
        api.resumeRequests()
        await pull.value
        #expect(session.effects == ["power"])
        #expect(session.today.cadence.lastAttempt == nil)
        #expect(api.billSiteIDs.isEmpty)
    }

    @Test func retiredBillCannotUpdateCacheOrConsumers() async {
        let api = DashboardAPISpy()
        api.holdBill = true
        let session = Session(api: api)
        let pull = Task { await session.refreshBill(trigger: .userGesture) }
        await api.waitUntilBillRequestStarts()
        session.siteGeneration += 1
        api.resumeRequests()
        await pull.value
        #expect(session.effects.isEmpty)
        #expect(session.billSuccessGeneration == 0)
        #expect(session.bill.response == nil)
    }

    @Test func historyCannotClearPowerOrCommandReauthorization() async {
        let api = DashboardAPISpy()
        let session = Session(api: api)
        api.powerError = PWUsageAPIError.requestRejected(statusCode: 409, message: "TESLA_CONNECTION_REQUIRED")
        await session.refreshAll(trigger: .userGesture)
        #expect(session.requiresTeslaReconnect)
        #expect(session.effects == ["suspend", "today", "bill", "flows"])
        session.requiresTeslaCommandReauthorization = true
        api.powerError = nil
        await session.refreshPower(force: true)
        #expect(session.requiresTeslaReconnect)
        session.requiresTeslaCommandReauthorization = false
        await session.refreshPower(force: true)
        #expect(!session.requiresTeslaReconnect)
        #expect(session.effects.last == "restore")
    }
}
