import PWUsageCore

struct SmartShiftReminderKey: Equatable {
    let siteID: String
    let generation: Int
    let canRequestAccountData: Bool
    let jobID: String?
    let loadState: JobsLoadState
    let jobIDs: [String]
}

@MainActor
protocol SmartShiftReminderSession: AnyObject {
    var selectedSiteID: String { get }
    var canRequestAccountData: Bool { get }
    var siteGeneration: Int { get }
    var focusedEvVehicleJobID: String? { get set }
}

extension SmartShiftReminderSession {
    func reminderKey(for store: LoadProfileStore) -> SmartShiftReminderKey {
        SmartShiftReminderKey(siteID: selectedSiteID, generation: siteGeneration,
                              canRequestAccountData: canRequestAccountData,
                              jobID: focusedEvVehicleJobID, loadState: store.loadState,
                              jobIDs: store.profiles.map(\.id))
    }

    /// A missing job may be newer than the cache. Give it one fresh read before dropping
    /// the link. A replacement session can use the same home and job identifiers.
    func applyReminderLink(siteID: String, store: LoadProfileStore) async {
        guard !Task.isCancelled else { return }
        guard let jobID = focusedEvVehicleJobID, siteID == selectedSiteID, siteID == store.siteID else { return }
        let generation = siteGeneration
        func action() -> SmartShiftReminderLink.Action {
            SmartShiftReminderLink.action(jobID: jobID, jobIDs: store.profiles.map(\.id), loadState: store.loadState)
        }
        var next = action()
        if next == .drop {
            // Cached picks work offline. Only a missing job needs verified network access.
            guard canRequestAccountData, await store.refreshAndReportPublication(),
                  !Task.isCancelled, canRequestAccountData, generation == siteGeneration,
                  selectedSiteID == siteID, focusedEvVehicleJobID == jobID else { return }
            next = action()
        }
        switch next {
        case .select:
            try? store.selectProfile(id: jobID)
            focusedEvVehicleJobID = nil
        case .drop:
            focusedEvVehicleJobID = nil
        case .wait:
            break
        }
    }
}
