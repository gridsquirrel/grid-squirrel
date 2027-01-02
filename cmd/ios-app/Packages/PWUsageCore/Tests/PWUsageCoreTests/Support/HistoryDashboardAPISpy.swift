import Foundation
import PWUsageCore
#if SWIFT_PACKAGE
    @testable import PWUsagePresentation
#else
    @testable import PWUsage
#endif

@MainActor
final class HistoryDashboardAPISpy: MobileDashboardDataAPI,
    MobileConditionalDashboardDataAPI {
    let base = DashboardAPISpy()
    var status: MobileHistoryRefreshStatus
    var followUpError: PWUsageAPIError?
    var followUpStatuses: [MobileHistoryRefreshStatus] = []
    var todayEnergyDataThrough: Date?
    var billEnergyDataThrough: Date?
    private let power = FastDashboardAPISpy(now: Date.init)
    var powerRequests: Int { power.powerSiteIDs.count }

    init(status: MobileHistoryRefreshStatus) {
        self.status = status
    }

    func refreshToday(siteID: String, request: SiteTodayRefreshRequest) async throws -> SiteTodayRefreshResponse {
        let isCheckOnly = request.mode == .checkOnly
        if isCheckOnly, let followUpError { throw followUpError }
        let baseResponse = try await base.refreshToday(siteID: siteID, request: request)
        let followUpStatus = isCheckOnly && !followUpStatuses.isEmpty ? followUpStatuses.removeFirst() : nil
        let effectiveStatus = followUpStatus ?? status
        let day = todayEnergyDataThrough.map { Self.makeDay(through: $0) } ?? baseResponse.day
        return SiteTodayRefreshResponse(
            timeZone: baseResponse.timeZone,
            status: effectiveStatus,
            unchanged: false,
            day: day,
            etag: baseResponse.etag
        )
    }

    private static func makeDay(through: Date) -> SiteDayRecord {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let dayStart = calendar.startOfDay(for: through)
        let slotIndex = min(287, max(0, Int(through.timeIntervalSince(dayStart) / 300) - 1))
        var solarWh = [Double?](repeating: nil, count: 288)
        var loadWh = [Double?](repeating: nil, count: 288)
        solarWh[slotIndex] = 200
        loadWh[slotIndex] = 100
        return SiteDayRecord(
            day: SiteTimeZone(calendar.timeZone).localDayString(for: through),
            dayStart: dayStart,
            status: .open,
            final: false,
            fetchedAt: through,
            totals: DayEnergyTotals(
                solarWh: 2_000,
                loadWh: 1_000,
                importWh: 3_000,
                exportWh: 0,
                chargeWh: 0,
                dischargeWh: 4_000
            ),
            solarWh: solarWh,
            loadWh: loadWh
        )
    }

    func fetchLivePower(siteID: String) async throws -> MobileLivePowerResponse {
        try await power.fetchLivePower(siteID: siteID)
    }

    func fetchBill(siteID: String) async throws -> MobileBillResponse {
        let response = try await base.fetchBill(siteID: siteID)
        guard let billEnergyDataThrough else { return response }
        return MobileBillResponse(
            version: response.version, site: response.site, currentBill: response.currentBill,
            loadTiming: response.loadTiming, tariffReattribution: response.tariffReattribution,
            sources: .init(calculatedAt: response.sources.calculatedAt, energyDataThrough: billEnergyDataThrough),
            outlook: response.outlook, revision: response.revision
        )
    }

    func fetchBill(siteID: String, reusing cached: MobileBillResponse?) async throws -> MobileBillResponse {
        try await fetchBill(siteID: siteID)
    }
}
