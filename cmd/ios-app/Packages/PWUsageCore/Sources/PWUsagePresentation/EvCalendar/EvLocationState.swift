import Foundation
import Observation
import PWUsageCore

/// A move blocks cached distances immediately. A verified forecast retires pre-move
/// editors, while the settings screen waits for the subsequent trips request to settle.
@MainActor
@Observable
final class EvLocationState {
    private(set) var pending = false
    private(set) var revision = 0
    private(set) var syncRevision = 0

    func restore(pending: Bool) {
        guard self.pending != pending else { return }
        self.pending = pending
    }

    func finishTripSync() {
        syncRevision += 1
    }

    func acceptsMutation(startedAt revision: Int) -> Bool {
        !pending && revision == self.revision
    }

    /// Only a current forecast request can finish a move. A mutation response may
    /// predate it, and a failed calendar sync can return the previous cached plan.
    func validate(_ forecast: EvCalendarForecast, siteID: String) throws {
        guard forecast.siteId == siteID else { throw PWUsageAPIError.invalidResponse }
        guard pending else { return }
        // A viewer's feed error can coexist with a valid partial plan. Only the
        // server can check distances belonging to other members of this home.
        let parsed = forecast.subscriptions.contains { $0.lastParsedAt != nil }
        let usable: Bool = switch forecast.syncStatus {
        case nil, "ok", "not_modified", "no_cars": true
        case "sync_failed", "no_home_location": false
        // A failed personal feed cannot vouch for other members’ trips. The
        // server can still explicitly confirm their routes are current.
        case "fetch_failed", "http_error", "network", "timeout", "not_calendar", "too_large",
             "too_many_redirects", "invalid_url", "not_https", "credentials_in_url", "blocked_address":
            forecast.hasStaleTripEstimates == false
        default: parsed && forecast.hasStaleTripEstimates == false
        }
        if forecast.hasCalendars, forecast.hasStaleTripEstimates == true || !usable {
            throw URLError(.cannotLoadFromNetwork)
        }
        revision += 1
        pending = false
    }
}
