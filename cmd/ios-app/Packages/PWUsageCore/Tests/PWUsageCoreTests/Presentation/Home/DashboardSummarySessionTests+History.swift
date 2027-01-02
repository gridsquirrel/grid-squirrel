import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

extension DashboardSummarySessionTests {
    @Test("An import still pending gets bounded read-only follow-ups")
    func pendingHistoryGetsBoundedFollowUps() async throws {
        let api = HistoryDashboardAPISpy(status: .pending)
        let coordinator = Session(api: api)
        coordinator.historyRefresh.pendingDelays = [.milliseconds(1), .milliseconds(1)]
        coordinator.scenePhaseChanged(isActive: true)

        try await eventually { coordinator.refreshSettled }

        #expect(api.powerRequests == 1)
        #expect(coordinator.power.response?.sources.liveStatusAt != nil)
        #expect(api.base.todayRequests.map(\.mode) == [.automatic, .checkOnly, .checkOnly])
        #expect(coordinator.today.response?.status == .pending)
        #expect(api.base.billSiteIDs.count == 1)
    }

    @Test("Follow-ups stop once the import is no longer pending")
    func pendingHistoryStopsWhenSettled() async throws {
        let api = HistoryDashboardAPISpy(status: .pending)
        api.followUpStatuses = [.pending, .current]
        let coordinator = Session(api: api)
        coordinator.historyRefresh.pendingDelays = [.milliseconds(1), .milliseconds(1), .milliseconds(1)]
        coordinator.scenePhaseChanged(isActive: true)

        try await eventually { coordinator.refreshSettled }

        #expect(api.base.todayRequests.map(\.mode) == [.automatic, .checkOnly, .checkOnly])
        #expect(coordinator.today.response?.status == .current)
    }

    @Test("A summary left pending is rechecked on the short cadence")
    func pendingHistoryUsesShortCadence() async throws {
        let clock = DashboardTestClock()
        let api = HistoryDashboardAPISpy(status: .pending)
        let coordinator = Session(api: api, clock: clock)
        coordinator.historyRefresh.pendingDelays = []
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        #expect(api.base.todayRequests.map(\.mode) == [.automatic])

        clock.advance(minutes: 6)
        api.status = .current
        await coordinator.refreshDue()
        #expect(api.base.todayRequests.map(\.mode) == [.automatic, .automatic])

        clock.advance(minutes: 6)
        await coordinator.refreshDue()
        #expect(api.base.todayRequests.map(\.mode) == [.automatic, .automatic])
    }

    @Test("A foreground recovery fetches one bill when the summary imported new history")
    func foregroundRecoveryRecalculatesTheBill() async throws {
        let clock = DashboardTestClock()
        let api = HistoryDashboardAPISpy(status: .awaitingData)
        let coordinator = Session(api: api, clock: clock)
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }
        #expect(api.base.billSiteIDs.count == 1)

        coordinator.scenePhaseChanged(isActive: false)
        clock.advance(minutes: 6)
        api.status = .changed
        coordinator.scenePhaseChanged(isActive: true)
        try await eventually { coordinator.refreshSettled }

        #expect(api.base.todayRequests.map(\.mode) == [.automatic, .automatic])
        #expect(api.base.billSiteIDs.count == 2)
    }

    @Test("A pull shares an overlapping summary when it just imported history")
    func pullSharesAnOverlappingSuccessfulImport() async throws {
        let api = HistoryDashboardAPISpy(status: .changed)
        api.base.holdToday = true
        let coordinator = Session(api: api)
        coordinator.scenePhaseChanged(isActive: true)
        await api.base.waitUntilTodayRequestStarts()

        let pull = Task { await coordinator.refreshAll(trigger: .userGesture) }
        try await eventually { coordinator.scheduler.manualRefreshCount == 1 }
        api.base.resumeTodayRequests()
        await pull.value

        #expect(api.base.todayRequests.map(\.mode) == [.automatic])
        #expect(api.base.billSiteIDs.count == 1)
    }

    @Test("Changed history invalidates a bill that began before the import")
    func changedHistoryRecalculatesAnInFlightBill() async throws {
        let api = HistoryDashboardAPISpy(status: .changed)
        api.base.holdBill = true
        let coordinator = Session(api: api)
        let existingBill = Task { await coordinator.refreshBill(trigger: .screenAppearance) }
        await api.base.waitUntilBillRequestStarts()

        let pull = Task { await coordinator.refreshAll(trigger: .userGesture) }
        try await eventually { coordinator.today.response != nil }
        api.base.resumeBillRequests()
        await existingBill.value
        await pull.value

        #expect(api.base.billSiteIDs.count == 2)
    }

    @Test("A screen opened at sign-in waits for today and prices the bill once from current history")
    func freshSignInScreenBillWaitsForToday() async throws {
        let staleThrough = Date(timeIntervalSince1970: 1_700_006_400)
        let freshThrough = staleThrough.addingTimeInterval(15 * 3_600)
        let api = HistoryDashboardAPISpy(status: .current)
        api.todayEnergyDataThrough = freshThrough
        api.billEnergyDataThrough = staleThrough
        api.base.holdToday = true
        let coordinator = Session(api: api)
        coordinator.scenePhaseChanged(isActive: true)
        await api.base.waitUntilTodayRequestStarts()

        // Smart Shift appears before today finishes. Pricing the bill now would only price the
        // stale history and have the refresh price it again, so the screen waits for today.
        let screen = Task { await coordinator.refreshBill(trigger: .screenAppearance) }
        try await staysTrue { api.base.billSiteIDs.isEmpty }

        api.billEnergyDataThrough = freshThrough
        api.base.resumeTodayRequests()
        await screen.value
        try await eventually { coordinator.refreshSettled }

        #expect(api.base.billSiteIDs.count == 1)
        #expect(coordinator.bill.response?.sources.energyDataThrough == freshThrough)
    }
}
