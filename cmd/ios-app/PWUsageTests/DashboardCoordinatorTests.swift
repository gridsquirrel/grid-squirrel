import Foundation
@testable import PWUsage
import PWUsageCore
import Testing

@MainActor
@Suite("Dashboard Coordinator Tests", .serialized)
struct DashboardCoordinatorTests {
    @Test("Fast power polls each minute while history and bill stay on thirty minute cadences")
    func fastPowerDoesNotPollHistory() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, clock: clock, timerInterval: nil)
        coordinator.scenePhaseChanged(isActive: true)
        await coordinator.refreshDue()
        for _ in 1 ..< 60 {
            clock.advance(minutes: 1)
            await coordinator.refreshDue()
        }
        #expect(api.powerSiteIDs.count == 60)
        #expect(api.summary.todaySiteIDs.count == 2)
        #expect(api.summary.billSiteIDs.count == 2)
        #expect(coordinator.power.response?.sources.liveStatusAt == clock.now)
        #expect(coordinator.today.lastSuccess != clock.now)
    }

    @Test("Foregrounding refreshes power even inside its poll cadence without repeating summaries")
    func raiseRefreshesPowerOnly() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, clock: clock, timerInterval: nil)
        coordinator.scenePhaseChanged(isActive: true)
        await coordinator.refreshDue()
        coordinator.scenePhaseChanged(isActive: false)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { api.powerSiteIDs.count == 2 && coordinator.power.lastSuccess != nil }
        await coordinator.refreshDue()
        #expect(api.summary.todaySiteIDs.count == 1)
        #expect(api.summary.billSiteIDs.count == 1)
    }

    @Test("Raising unsettles Home until its first refresh finishes, so stale cache never flashes a notice")
    func raiseUnsettlesUntilRefreshFinishes() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, clock: clock, timerInterval: nil)
        #expect(!coordinator.refreshSettled)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }

        coordinator.scenePhaseChanged(isActive: false)
        api.holdPower = true
        coordinator.scenePhaseChanged(isActive: true)
        #expect(!coordinator.refreshSettled)
        try await eventually { api.pendingPower != nil }
        #expect(!coordinator.refreshSettled)
        api.holdPower = false
        api.resumePower()
        try await eventually { coordinator.refreshSettled }

        // Later polls keep it settled rather than toggling it.
        clock.advance(minutes: 1)
        await coordinator.refreshDue()
        #expect(coordinator.refreshSettled)
    }
}

extension DashboardCoordinator {
    /// Builds a coordinator whose wall clock and monotonic cadence both follow the
    /// test clock, so `advance(minutes:)` moves the same two timelines a device would.
    convenience init(
        siteID: String,
        api: any MobileDashboardDataAPI,
        planningAPI: (any MobileLoadPlanningDataAPI)? = nil,
        accountScopeID: String? = nil,
        clock: DashboardTestClock,
        timerInterval: Duration? = nil,
        siteStore: SiteStore? = nil
    ) {
        self.init(
            siteID: siteID, api: api, planningAPI: planningAPI, accountScopeID: accountScopeID,
            now: { clock.now }, cadenceNow: { clock.monotonicNow },
            timerInterval: timerInterval, siteStore: siteStore
        )
    }
}
