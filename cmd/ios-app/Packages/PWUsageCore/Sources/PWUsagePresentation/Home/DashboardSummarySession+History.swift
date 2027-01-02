import Foundation
import PWUsageCore

extension DashboardSummarySession {
    func startTodayTaskIfNeeded(
        trigger: DashboardRefreshTrigger, revalidatingHistory: Bool,
        since start: DashboardRefreshScheduler.Checkpoint
    ) {
        guard scheduler.needsToday(since: start, forceImport: trigger == .userGesture,
                                   historyChanged: today.response?.status == .changed) else { return }
        let interval = historyRefresh.interval(
            status: today.response?.status, through: todayEnergyDataThrough,
            revalidating: revalidatingHistory, at: now()
        )
        guard trigger.skipsCadence || todayAwaitsFetch
            || today.cadence.isDue(at: cadenceNow(), interval: interval) else { return }
        refreshSettled = false
        requestToday(mode: trigger == .userGesture ? .force : .automatic)
    }

    @discardableResult
    func requestToday(mode: SiteTodayRefreshRequest.Mode) -> Task<Void, Never> {
        let siteID = selectedSiteID
        let generation = siteGeneration
        return scheduler.start(.today, importingHistory: mode == .force) { [self] in
            await performToday(siteID: siteID, generation: generation, mode: mode)
        }
    }

    private func performToday(siteID: String, generation: Int, mode: SiteTodayRefreshRequest.Mode) async {
        do {
            let request = historyRefresh.request(mode: mode, previous: today.response, at: now())
            let response = try await api.refreshToday(siteID: siteID, request: request)
            guard canPublishToday(generation: generation) else { return }
            await publishToday(response, siteID: siteID, generation: generation)
            if response.status == .pending {
                await checkPendingHistory(siteID: siteID, generation: generation)
            }
            guard canPublishToday(generation: generation) else { return }
            recordAttempt(.today)
        } catch {
            // This task's own cancellation is not a failure, whatever error the
            // transport surfaced. A cancellation the app did not cause is real.
            guard !Task.isCancelled else { return }
            guard generation == siteGeneration else { return }
            recordAttempt(.today)
            handle(error, generation: generation, endpoint: .today)
        }
    }

    func canPublishToday(generation: Int) -> Bool {
        generation == siteGeneration && canRequestAccountData && !Task.isCancelled
    }

    private func checkPendingHistory(siteID: String, generation: Int) async {
        do {
            try await historyRefresh.checkPending(
                siteID: siteID, api: api,
                canContinue: { isForeground && canPublishToday(generation: generation) },
                current: { (today.response, now()) },
                publish: { await publishToday($0, siteID: siteID, generation: generation) }
            )
        } catch {
            handlePendingCheckFailure(error, generation: generation)
        }
    }

    private func handlePendingCheckFailure(_ error: any Error, generation: Int) {
        guard isForeground, canPublishToday(generation: generation),
              let failure = error as? PWUsageAPIError else { return }
        // The pending response is still usable on transient failure.
        switch failure {
        case .signInRequired, .requestRejected(statusCode: 409, message: "TESLA_CONNECTION_REQUIRED"):
            handle(failure, generation: generation, endpoint: .today)
        default: break
        }
    }

    private func publishToday(
        _ response: SiteTodayRefreshResponse,
        siteID: String,
        generation: Int
    ) async {
        let successTime = now()
        let update = TodayHistoryUpdate(
            response: response, previous: today.response, bill: bill.response, at: successTime
        )
        if update.advancesHistory { scheduler.historyAdvanced() }
        let isFirstToday = today.response == nil || today.isRestored
        today.response = update.state
        today.lastSuccess = successTime
        today.isRestored = false
        today.isUnavailable = false
        today.freshReadingWait = nil
        teslaConnectionRestored()

        await applyTodayHistory(update, response: response, siteID: siteID,
                                generation: generation, isFirstToday: isFirstToday)
    }
}
