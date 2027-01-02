import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

extension DashboardSummarySessionTests {
    @Test("Returning retries missing energy once without forcing an import")
    func foregroundRevalidatesMissingEnergy() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = Session(api: api, clock: clock)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        #expect(api.summary.todayRequests.map(\.mode) == [.automatic])

        coordinator.scenePhaseChanged(isActive: false)
        clock.advance(minutes: 6)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        #expect(api.summary.todayRequests.map(\.mode) == [.automatic, .automatic])

        coordinator.scenePhaseChanged(isActive: false)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        #expect(api.summary.todayRequests.map(\.mode) == [.automatic, .automatic])
    }

    @Test("Live power is not polled while no screen shows it")
    func hiddenLivePowerIsNotPolled() async {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = Session(api: api, clock: clock)
        coordinator.livePowerVisibilityChanged(false)
        coordinator.scenePhaseChanged(isActive: true)
        await coordinator.refreshDue()
        clock.advance(minutes: 1)
        await coordinator.refreshDue()
        #expect(api.powerSiteIDs.isEmpty)
        #expect(api.summary.todaySiteIDs.count == 1, "The summary keeps its own thirty minute cadence.")
    }

    @Test("Becoming active with live power hidden does not fetch it")
    func hiddenLivePowerSkipsForegroundFetch() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = Session(api: api, clock: clock)
        coordinator.livePowerVisibilityChanged(false)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        #expect(api.powerSiteIDs.isEmpty)
    }

    @Test("A user refresh still fetches hidden live power")
    func userRefreshFetchesHiddenLivePower() async {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = Session(api: api, clock: clock)
        coordinator.livePowerVisibilityChanged(false)
        await coordinator.refreshAll(trigger: .userGesture)
        #expect(api.powerSiteIDs.count == 1)
    }

    @Test("Showing live power fetches a stale reading at once and polling resumes")
    func showingLivePowerFetchesWhenDue() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = Session(api: api, clock: clock)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        #expect(api.powerSiteIDs.count == 1)

        coordinator.livePowerVisibilityChanged(false)
        clock.advance(minutes: 1)
        await coordinator.refreshDue()
        #expect(api.powerSiteIDs.count == 1)

        coordinator.livePowerVisibilityChanged(true)
        try await eventually { api.powerSiteIDs.count == 2 }
        clock.advance(minutes: 1)
        await coordinator.refreshDue()
        #expect(api.powerSiteIDs.count == 3)
    }

    @Test("Showing live power within its cadence, or in the background, makes no request")
    func showingLivePowerRespectsCadenceAndForeground() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = Session(api: api, clock: clock)
        coordinator.livePowerVisibilityChanged(false)
        coordinator.livePowerVisibilityChanged(true)
        try await staysTrue { api.powerSiteIDs.isEmpty }

        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        coordinator.livePowerVisibilityChanged(false)
        coordinator.livePowerVisibilityChanged(true)
        try await staysTrue { api.powerSiteIDs.count == 1 }
    }

    @Test("Power failures route through the shared endpoint handler")
    func powerFailuresRouteThroughSharedHandler() async {
        let coordinator = Session(api: DashboardAPISpy())
        coordinator.handle(PWUsageAPIError.recoverableServerError(statusCode: 503),
                           generation: coordinator.siteGeneration,
                           endpoint: .power)
        #expect(coordinator.power.isUnavailable)
    }
}
