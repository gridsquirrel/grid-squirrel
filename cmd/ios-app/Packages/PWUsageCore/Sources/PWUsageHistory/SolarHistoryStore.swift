import Foundation
import PWUsageCore

enum SolarHistorySyncResult: Equatable, Sendable { case disabled, synced(timeZone: TimeZone) }

actor SolarHistoryStore {
    static let shared = SolarHistoryStore()
    /// How many days back `hourlyActuals` reads.
    static let actualsDays = 14
    /// How many site-local days back a first sync reads; older days come from the user's load.
    static let syncedDays = 365
    private typealias StoredDay = SolarHistoryStoredDay
    private typealias Persisted = SolarHistoryPersisted

    private struct PageSyncSummary {
        let timeZone: TimeZone
        let maxFetchedAt: Date?
    }

    private struct PageSyncContext {
        let scope: SolarForecastSiteScope
        let api: any SiteDaysAPI
        let now: Date
        let startingFrom: String
        let token: SolarHistorySyncToken
    }

    var archive: SolarHistoryArchive
    var syncQueue = SolarHistorySyncQueue()

    init(fileManager: FileManager = .default, directory customDirectory: URL? = nil) {
        archive = SolarHistoryArchive(fileManager: fileManager, directory: customDirectory)
    }

    func sync(
        scope: SolarForecastSiteScope,
        api: any SiteDaysAPI,
        now: Date = .now
    ) async throws -> SolarHistorySyncResult {
        let id = UUID()
        let token = try await acquireSync(scope: scope, id: id)
        defer { syncQueue.release(scope: scope, id: id) }
        var state = try archive.load(scope)
        let zone = TimeZone(identifier: state.timeZone ?? "UTC") ?? .gmt
        // The endpoint returns the site zone only with page one. Bootstrap 366 UTC days back, which
        // is never after the site-local 365-day boundary, then drop the boundary days it over-reads.
        let scanStart: Date
        if state.syncedThrough == nil {
            scanStart = state.timeZone == nil
                ? Self.utcBootstrapDate(now: now)
                : Self.localDay(daysBefore: Self.syncedDays, now: now, timeZone: zone)
        } else {
            scanStart = Self.localDay(daysBefore: 400, now: now, timeZone: zone)
        }
        let from = Self.dayString(scanStart, timeZone: zone)
        let pageContext = PageSyncContext(
            scope: scope, api: api, now: now, startingFrom: from,
            token: token)
        let summary = try await fetchPages(pageContext, state: &state)
        try validateSync(token, for: scope)
        state.isEnabled = true
        state.timeZone = summary.timeZone.identifier
        if let maxFetchedAt = summary.maxFetchedAt { state.syncedThrough = maxFetchedAt.addingTimeInterval(-300) }
        state.syncedAt = now
        applyLateDays(scope: scope, to: &state)
        try validateSync(token, for: scope)
        try archive.save(&state, scope: scope)
        return .synced(timeZone: summary.timeZone)
    }

    /// Merge a single day record (for example from `POST /api/site/[id]/days/today/refresh`)
    /// so today's flow series and 14-day solar actuals update immediately without a `/days` fetch.
    func merge(day: SiteDayRecord, timeZone: TimeZone, scope: SolarForecastSiteScope) throws {
        try mergeDays([day], timeZone: timeZone, scope: scope)
    }

    /// Merge a page of fetched day records in a single write without moving the sync watermark.
    func merge(days: [SiteDayRecord], timeZone: TimeZone, scope: SolarForecastSiteScope) throws {
        guard !days.isEmpty else { return }
        try mergeDays(days, timeZone: timeZone, scope: scope)
    }

    private func mergeDays(_ days: [SiteDayRecord], timeZone: TimeZone, scope: SolarForecastSiteScope) throws {
        var state = try archive.load(scope)
        state.timeZone = state.timeZone ?? timeZone.identifier
        state.isEnabled = true
        _ = store(days: days, in: &state, maximumFetchedAt: nil)
        try archive.save(&state, scope: scope)
        syncQueue.record(days, for: scope)
    }

    private func fetchPages(_ context: PageSyncContext, state: inout Persisted) async throws -> PageSyncSummary {
        let watermark = state.syncedThrough
        var pageFrom = context.startingFrom
        var maxFetchedAt: Date?
        var checkedLocalStart = state.timeZone != nil
        var resultZone: TimeZone?
        var canRetryBoundary = watermark != nil
        syncPages: while true {
            try Task.checkCancellation()
            let response: SiteDaysResponse
            do {
                response = try await context.api.fetchSiteDays(
                    siteID: context.scope.siteID, from: pageFrom, changedSince: watermark)
            } catch PWUsageAPIError.requestRejected(statusCode: 400, message: _) where canRetryBoundary {
                try validateSync(context.token, for: context.scope)
                canRetryBoundary = false
                let zone = state.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
                pageFrom = Self.dayString(Self.localDay(daysBefore: 399, now: context.now, timeZone: zone),
                                          timeZone: zone)
                continue syncPages
            }
            canRetryBoundary = false
            try validateSync(context.token, for: context.scope)
            let siteZone = response.timeZone
            resultZone = siteZone
            var pageDays = response.days
            if !checkedLocalStart {
                checkedLocalStart = true
                let exactStart = Self.dayString(
                    Self.localDay(daysBefore: 365, now: context.now, timeZone: siteZone), timeZone: siteZone)
                if pageFrom > exactStart {
                    state.days.removeAll()
                    maxFetchedAt = nil
                    pageFrom = exactStart
                    continue syncPages
                }
                pageDays = Self.droppingBoundaryDays(
                    response.days, from: pageFrom, before: exactStart, timeZone: siteZone)
            }
            maxFetchedAt = store(days: pageDays, in: &state, maximumFetchedAt: maxFetchedAt)
            if let nextFrom = response.nextFrom { pageFrom = nextFrom } else { break syncPages }
        }
        return PageSyncSummary(timeZone: resultZone ?? .gmt, maxFetchedAt: maxFetchedAt)
    }

    func store(
        days: [SiteDayRecord],
        in state: inout SolarHistoryPersisted,
        maximumFetchedAt: Date?
    ) -> Date? {
        var latestFetchedAt = maximumFetchedAt
        var replacements: [Date: SolarHistoryStoredDay] = [:]
        for day in days where day.status != .missing {
            if let fetchedAt = day.fetchedAt {
                latestFetchedAt = max(latestFetchedAt ?? fetchedAt, fetchedAt)
            }
            replacements[day.dayStart] = Self.makeStoredDay(from: day)
            state.dirtyYears.insert(SolarHistoryYearFiles.year(of: day.dayStart))
        }
        guard !replacements.isEmpty else { return latestFetchedAt }
        // One pass over the stored days, not one per incoming day: a 92-day page against a year of days.
        state.days.removeAll { replacements[$0.dayStart] != nil }
        state.days.append(contentsOf: replacements.values.sorted { $0.dayStart < $1.dayStart })
        return latestFetchedAt
    }

    /// Days older than this are kept but not read by detection or the day strip.
    static let detectionWindowDays = 400

    /// The recent window layout detection and the day strip read: the days the store held before
    /// it kept the whole history. `allSamples` reads everything.
    func samples(scope: SolarForecastSiteScope, now: Date = .now) throws -> [(timestamp: Date, solarWh: Double)] {
        try EnergyHistory.samples(of: windowedDays(archive.load(scope), now: now))
    }

    /// Every stored day, for work that looks across years.
    func allSamples(scope: SolarForecastSiteScope) throws -> [(timestamp: Date, solarWh: Double)] {
        try EnergyHistory.samples(of: archive.load(scope).days)
    }

    private func windowedDays(_ state: Persisted, now: Date) -> [StoredDay] {
        let zone = state.timeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        let start = Self.localDay(daysBefore: Self.detectionWindowDays, now: now, timeZone: zone)
        return state.days.filter { $0.dayStart >= start }
    }

    /// Site-local days holding any reading in the recent window, oldest first.
    func storedDays(scope: SolarForecastSiteScope, now: Date = .now) throws -> [String] {
        let state = try archive.load(scope)
        return EnergyHistory.readingDays(windowedDays(state, now: now), timeZone: state.timeZone)
    }

    /// Site-local days holding any reading, across the whole history, oldest first.
    func allStoredDays(scope: SolarForecastSiteScope) throws -> [String] {
        let state = try archive.load(scope)
        return EnergyHistory.readingDays(state.days, timeZone: state.timeZone)
    }

    func lastDay(scope: SolarForecastSiteScope) throws -> String? {
        let state = try archive.load(scope)
        guard let dayStart = state.days.map(\.dayStart).max(),
              let zone = state.timeZone.flatMap(TimeZone.init(identifier:)) else { return nil }
        return Self.dayString(dayStart, timeZone: zone)
    }

    func timeZone(scope: SolarForecastSiteScope) throws -> TimeZone? {
        guard let identifier = try archive.load(scope).timeZone else { return nil }
        return TimeZone(identifier: identifier)
    }

    func isSynced(scope: SolarForecastSiteScope, within interval: TimeInterval, now: Date) throws -> Bool {
        let state = try archive.load(scope)
        guard let timestamp = state.syncedAt ?? state.syncedThrough else { return false }
        return now.timeIntervalSince(timestamp) < interval
    }

    func isEnabled(scope: SolarForecastSiteScope) throws -> Bool? {
        try archive.load(scope).isEnabled
    }

    func hourlyActuals(scope: SolarForecastSiteScope, now: Date = .now) throws -> [MobileSolarActualsHour] {
        let state = try archive.load(scope)
        return EnergyHistory.hourlyActuals(state.days, timeZone: state.timeZone, now: now,
                                           daysBack: Self.actualsDays).map {
            MobileSolarActualsHour(hourStart: $0.hourStart, energyWh: $0.energyWh, complete: $0.complete)
        }
    }

    func remove(scope: SolarForecastSiteScope) throws {
        syncQueue.invalidate(scope)
        try archive.remove(scope: scope)
    }

    func removeAll() throws {
        syncQueue.invalidateAll()
        try archive.removeAll()
    }
}
