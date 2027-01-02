import Foundation
@testable import PWUsage
import PWUsageCore
import Testing

extension DashboardCoordinatorTests {
    @Test("The pending check preserves the summary on transient failure and respects sign-in")
    func pendingCheckFailurePreservesSummaryAndAuthorization() async throws {
        let api = HistoryDashboardAPISpy(status: .pending)
        api.followUpError = .recoverableServerError(statusCode: 503)
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, timerInterval: nil)
        coordinator.historyRefresh.pendingDelays = [.milliseconds(1), .milliseconds(1)]
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }

        #expect(!coordinator.today.isUnavailable)
        #expect(coordinator.today.response?.status == .pending)

        api.followUpError = .signInRequired
        await coordinator.refreshAll(trigger: .userGesture)

        #expect(coordinator.requiresSignIn)
        #expect(coordinator.today.response == nil)
    }

    @Test("A Bill pull skips recalculation if its early bill used unchanged history")
    func unchangedHistoryKeepsEarlyBill() async throws {
        let api = HistoryDashboardAPISpy(status: .current)
        api.base.holdToday = true
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, timerInterval: nil)
        let pull = Task { await coordinator.billOutlookRefreshed() }
        await api.base.waitUntilTodayRequestStarts()
        try await eventually { coordinator.bill.response != nil }

        api.base.resumeRequests()
        await pull.value

        #expect(api.base.billSiteIDs.count == 1)
        #expect(api.base.todayRequests.map(\.mode) == [.force])
    }
}
