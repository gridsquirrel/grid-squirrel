import Foundation
@testable import PWUsage
import PWUsageCore
import Testing

extension DashboardCoordinatorTests {
    @Test("A Bill pull imports history, then recalculates the bill from it")
    func billPullImportsHistoryWithoutWaitingToShowABill() async throws {
        let api = DashboardAPISpy()
        api.holdToday = true
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, now: Date.init, timerInterval: nil)
        coordinator.scenePhaseChanged(isActive: true)
        // The poll and the pull both wait on one live power request. Whichever resumes first
        // sends the next Today request, so start the pull only once the poll's is in flight.
        await api.waitUntilTodayRequestStarts()

        let pull = Task { await coordinator.billOutlookRefreshed() }
        try await eventually { api.billSiteIDs.count == 1 && api.todaySiteIDs.count == 1 }

        api.resumeHeldTodayRequests()
        try await eventually { api.todayRequests.map(\.mode) == [.automatic, .force] }
        api.todayStatus = .changed
        api.resumeRequests()
        await pull.value

        #expect(api.todayRequests.map(\.mode) == [.automatic, .force],
                "The scene's poll, then the pull's history import.")
        #expect(api.billSiteIDs.count == 2, "The bill must also follow the imported history.")
    }

    @Test("refreshAll and refreshBill early return when requiresSignIn is true")
    func refreshesEarlyReturnWhenRequiresSignIn() async {
        let api = DashboardAPISpy()
        api.todayError = PWUsageAPIError.signInRequired
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api,
                                               now: { Date(timeIntervalSince1970: 0) },
                                               timerInterval: nil)
        coordinator.scenePhaseChanged(isActive: true)
        await coordinator.refreshDue()
        #expect(coordinator.requiresSignIn)

        let todayCount = api.todaySiteIDs.count
        let billCount = api.billSiteIDs.count

        await coordinator.refreshAll(trigger: .userGesture)
        await coordinator.refreshBill(trigger: .userGesture)

        #expect(api.todaySiteIDs.count == todayCount)
        #expect(api.billSiteIDs.count == billCount)
    }
}
