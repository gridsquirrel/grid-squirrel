import Foundation
@testable import PWUsage
import PWUsageCore
import Testing

extension DashboardCoordinatorTests {
    @Test("Site switch resets cadence and ignores old site response")
    func siteSwitchResetsCadenceAndIgnoresOldSiteResponse() async {
        let clock = DashboardTestClock()
        let api = DashboardAPISpy()
        api.holdToday = true
        api.holdBill = true
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, clock: clock, timerInterval: nil)
        coordinator.scenePhaseChanged(isActive: true)
        let first = Task { await coordinator.refreshDue() }
        await api.waitUntilTodayRequestStarts()

        coordinator.selectSite("site-2")
        await Task.yield()
        api.resumeRequests()
        await first.value
        await coordinator.refreshDue()

        #expect(api.todaySiteIDs == ["site-1", "site-2"])
        #expect(api.billSiteIDs == ["site-2"])
        #expect(coordinator.selectedSiteID == "site-2")
        #expect(coordinator.today.response?.day != nil)
        #expect(coordinator.bill.response?.site.id == "site-2")
    }

    @Test("Unauthorized stops polling and signals sign-in")
    func unauthorizedStopsPollingAndSignalsSignIn() async {
        let api = DashboardAPISpy()
        api.todayError = PWUsageAPIError.signInRequired
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api,
                                               now: { Date(timeIntervalSince1970: 0) },
                                               timerInterval: nil)
        coordinator.scenePhaseChanged(isActive: true)
        await coordinator.refreshDue()

        #expect(coordinator.requiresSignIn)
        #expect(!coordinator.isForeground)
        #expect(coordinator.today.cadence.lastAttempt != nil)
        #expect(coordinator.today.lastSuccess == nil)
        let todayRequestsAfterUnauthorized = api.todaySiteIDs.count
        let billRequestsAfterUnauthorized = api.billSiteIDs.count

        await coordinator.refreshDue()
        #expect(api.todaySiteIDs.count == todayRequestsAfterUnauthorized)
        #expect(api.billSiteIDs.count == billRequestsAfterUnauthorized)

        api.todayError = nil
        coordinator.authenticationRestored()
        await coordinator.refreshDue()
        #expect(!coordinator.requiresSignIn)
        #expect(api.todaySiteIDs.count == todayRequestsAfterUnauthorized + 1)
    }

    @Test("Regression pin: a released coordinator is deallocated, so its deinit backstop runs")
    func releasedCoordinatorIsDeallocated() async throws {
        let api = DashboardAPISpy()
        var coordinator: DashboardCoordinator? = DashboardCoordinator(
            siteID: "site-1", api: api, now: { Date(timeIntervalSince1970: 0) },
            timerInterval: .seconds(3_600)
        )
        coordinator?.scenePhaseChanged(isActive: true)
        #expect(coordinator?.pollingTimerIsActive == true)
        // Keeps `[weak self]` in the timer loop so `deinit` remains reachable.
        weak let released = coordinator
        coordinator = nil
        for _ in 0 ..< 200 where released != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(released == nil, "The polling timer must not keep the coordinator alive.")
    }

    @Test("Tearing down the coordinator discards a today response that is still in flight")
    func teardownDiscardsInFlightLiveResponse() async throws {
        let api = DashboardAPISpy()
        api.holdToday = true
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api,
                                               now: { Date(timeIntervalSince1970: 0) },
                                               timerInterval: .milliseconds(20))
        coordinator.scenePhaseChanged(isActive: true)
        let tick = Task { await coordinator.refreshDue() }
        await api.waitUntilTodayRequestStarts()
        coordinator.authenticationInvalidated()
        coordinator.scenePhaseChanged(isActive: false)
        api.resumeRequests()
        await tick.value
        #expect(coordinator.today.response == nil)
        #expect(coordinator.today.lastSuccess == nil)
    }
}
