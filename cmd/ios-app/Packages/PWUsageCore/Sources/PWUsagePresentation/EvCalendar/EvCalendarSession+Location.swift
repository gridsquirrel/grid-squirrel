import Foundation
import OSLog
import PWUsageCore

extension EvCalendarSession {
    func invalidateUnverifiedLocation(_ scope: SolarForecastSiteScope) async {
        if selectedSiteID == scope.siteID {
            invalidateLocationPlan()
            forecast.failWaitingPlan()
        } else {
            markLocationPending(for: scope)
        }
        await reminders.clearPending(for: scope.siteID)?.value
    }

    // A committed location needs a complete sync even when its sheet disappears.
    // Subsequent edits wait, then request a fresh forecast using their own settings.
    func syncSavedLocation(siteID: String, generation: Int) async {
        guard isCurrent(siteID: siteID, generation: generation) else { return }
        // Record the committed move before another sync or a home switch can intervene.
        invalidateLocationPlan()
        let cleanup = reminders.clearPending(for: siteID)
        // Only the latest save owns the waiting state and can release queued readers.
        let previous = locationSync
        previous?.cancel()
        let sync = Task {
            defer { if !Task.isCancelled, generation == siteGeneration { locationSync = nil } }
            await previous?.value
            await cleanup?.value
            guard !Task.isCancelled, isCurrent(siteID: siteID, generation: generation) else { return }
            _ = await syncLinkedCalendars(afterLocationSave: true)
            if !Task.isCancelled, isCurrent(siteID: siteID, generation: generation),
               case .waiting = forecast.state {
                // A cancelled transport can return without publishing a result.
                forecast.failWaitingPlan()
            }
        }
        locationSync = sync
        await sync.value
    }

    private func invalidateLocationPlan() {
        // A location change invalidates the live forecast as well as its trips.
        // Keep the last complete offline snapshot untouched until a new forecast arrives.
        requireFreshDistances()
        restorePlan(loadSaved: false)
    }

    /// Another device can move this home. Persist the same validation requirement
    /// whether we saved the location here or received stale household estimates.
    func requireFreshDistances() {
        locationState.restore(pending: true)
        if let scope { markLocationPending(for: scope) }
    }

    private func markLocationPending(for scope: SolarForecastSiteScope) {
        do {
            try store.markLocationPending(for: scope)
        } catch {
            Logger(subsystem: "fm.rodeo.pwusage", category: "ev-plan")
                .error("Could not persist the pending location check")
        }
    }

    /// The server can commit a change before or after the move's forecast read.
    /// Once the location changes, only a new read can account for both writes.
    func applyMutationForecast(
        _ forecast: EvCalendarForecast, generation: Int, revision: Int,
        trips: [EvTripForecast]? = nil, preserveMapStops: Bool = false
    ) async {
        guard isCurrent(siteID: forecast.siteId, generation: generation) else { return }
        guard await waitForLocationSync(), generation == siteGeneration else { return }
        if locationState.acceptsMutation(startedAt: revision) {
            if trips != nil || forecast.hasStaleTripEstimates == true {
                // An earlier read cannot supersede the edited trips or verify the new location.
                self.forecast.cancel()
            }
            if let trips, forecast.hasCalendars, forecast.hasStaleTripEstimates != true {
                tripCache.install(trips, for: forecast, preserveMapStops: preserveMapStops)
            }
            await applyForecast(forecast, generation: generation)
        } else {
            await refreshAfterCalendarEdit()
        }
    }

    func waitForLocationSync() async -> Bool {
        let generation = siteGeneration
        while let pending = locationSync {
            await pending.value
            guard generation == siteGeneration, !Task.isCancelled else { return false }
        }
        return true
    }
}
