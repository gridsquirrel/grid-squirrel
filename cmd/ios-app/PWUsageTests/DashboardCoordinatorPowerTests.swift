import Foundation
@testable import PWUsage
import PWUsageCore
import Testing

extension DashboardCoordinatorTests {
    @Test("A failed refresh still settles; a site switch unsettles until the new site refreshes")
    func failureSettlesAndSiteSwitchUnsettles() async throws {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        api.powerError = PWUsageAPIError.recoverableServerError(statusCode: 503)
        api.summary.todayError = URLError(.notConnectedToInternet)
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, clock: clock, timerInterval: nil)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }

        api.powerError = nil
        api.summary.todayError = nil
        api.holdPower = true
        coordinator.selectSite("site-2")
        #expect(!coordinator.refreshSettled)
        try await eventually { api.pendingPower != nil }
        api.holdPower = false
        api.resumePower()
        try await eventually { coordinator.refreshSettled }
    }

    @Test("A delayed fast reading cannot return after sign-out or a site change")
    func fastPowerRespectsSessionAndSiteGeneration() async throws {
        for signOut in [true, false] {
            let api = FastDashboardAPISpy(now: Date.init)
            api.holdPower = true
            let coordinator = DashboardCoordinator(siteID: "site-1", api: api, timerInterval: nil)
            let task = Task { await coordinator.refreshAll(trigger: .userGesture) }
            try await eventually { api.pendingPower != nil }
            if signOut { coordinator.authenticationInvalidated() } else { coordinator.selectSite("site-2") }
            api.resumePower()
            await task.value
            #expect(coordinator.power.response == nil)
            #expect(coordinator.today.response == nil)
            #expect(api.summary.todaySiteIDs.isEmpty)
        }
    }

    @Test("Fast power updates preserve summary source times and are persisted on backgrounding")
    func fastPowerPreservesSummaryAndWidgetTimes() async {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("site-store.json")
        let siteStore = SiteStore(fileURL: storeURL)
        siteStore.storeSites([MobileSite(id: "site-1", name: "Home", utility: "Utility")])
        let coordinator = DashboardCoordinator(
            siteID: "site-1", api: api, clock: clock, timerInterval: nil, siteStore: siteStore
        )
        coordinator.scenePhaseChanged(isActive: true)
        await coordinator.refreshDue()
        let today = coordinator.today.response
        let bill = coordinator.bill.response
        let initialToday = siteStore.today(siteID: "site-1")
        let initialPower = siteStore.power(siteID: "site-1")
        clock.advance(minutes: 1)
        await coordinator.refreshDue()
        #expect(coordinator.today.response == today)
        #expect(coordinator.bill.response == bill)
        #expect(siteStore.today(siteID: "site-1") == initialToday)
        #expect(siteStore.power(siteID: "site-1")?.response.sources.liveStatusAt == clock.now)
        #expect(SiteStore(fileURL: storeURL).power(siteID: "site-1")?.savedAt == initialPower?.savedAt)
        #expect(
            SiteStore(fileURL: storeURL).power(siteID: "site-1")?.response.sources.liveStatusAt
                == initialPower?.response.sources.liveStatusAt
        )
        coordinator.scenePhaseChanged(isActive: false)
        #expect(SiteStore(fileURL: storeURL).power(siteID: "site-1")?.response.sources.liveStatusAt == clock.now)
        #expect(SiteStore(fileURL: storeURL).today(siteID: "site-1")?.savedAt == initialToday?.savedAt)
    }

    @Test("Power endpoint failure marks live power unavailable without re-fetching today")
    func powerFailureMarksLivePowerUnavailable() async {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        api.powerError = PWUsageAPIError.requestRejected(statusCode: 404, message: nil)
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, clock: clock, timerInterval: nil)
        await coordinator.refreshAll(trigger: .userGesture)
        #expect(coordinator.livePowerIsUnavailable)
        #expect(!coordinator.today.isUnavailable)
        #expect(api.powerSiteIDs.count == 1)
        #expect(api.summary.todaySiteIDs.count == 1)
    }

    @Test("With the fast endpoint, live power availability follows that endpoint alone")
    func fastEndpointOwnsLivePowerAvailability() async {
        let clock = DashboardTestClock()
        let api = FastDashboardAPISpy(now: { clock.now })
        let coordinator = DashboardCoordinator(siteID: "site-1", api: api, clock: clock, timerInterval: nil)
        await coordinator.refreshAll(trigger: .userGesture)
        api.summary.todayError = PWUsageAPIError.recoverableServerError(statusCode: 503)
        clock.advance(minutes: 1)
        await coordinator.refreshAll(trigger: .userGesture)
        #expect(coordinator.today.isUnavailable)
        #expect(!coordinator.livePowerIsUnavailable)

        api.powerError = PWUsageAPIError.recoverableServerError(statusCode: 503)
        clock.advance(minutes: 1)
        await coordinator.refreshAll(trigger: .userGesture)
        #expect(coordinator.livePowerIsUnavailable)
    }
}
