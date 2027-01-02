import Foundation
import PWUsageCore

/// Derive the rows and their availability from one status snapshot and one clock reading.
/// The command path still validates the live session when the user taps.
struct BatterySaverSheetContent {
    enum Controls {
        case setup(preview: BatteryHoldSetupPreview?, hasTariff: Bool, canConfigure: Bool)
        case active(hold: BatteryHold, canRestore: Bool, canShowActivity: Bool)
    }

    let controls: Controls
    let showsActiveBadge: Bool
    let target: Int?
    let reserve: BatteryReserveSummary
    let elevatedUsageKW: Double?
    let progressTitle: String?

    init?(screen: BatterySaverScreen, charge: BatteryHoldCharge?, selection: Int,
          cache: SetupReserveCache, at now: Date, hasTariff: @autoclosure () -> Bool,
          elevatedUsageKW: @autoclosure () -> Double?) {
        guard screen.showsContent, let response = screen.state.response else { return nil }
        let state = screen.state
        progressTitle = BatteryHoldPresentation.progressTitle(for: state.pendingCommand)
        if let hold = response.hold {
            showsActiveBadge = state.statusIsCurrent(at: now)
            target = hold.targetReserve
            reserve = .original(hold.originalReserve)
            self.elevatedUsageKW = nil
            controls = .active(hold: hold,
                               canRestore: BatteryHoldPresentation.controlsAvailable(state: state, at: now),
                               canShowActivity: BatteryHoldPresentation.isConfirmed(state, at: now))
        } else {
            let preview = screen.preview(charge: charge, selection: selection)
            let tariff = hasTariff()
            showsActiveBadge = false
            target = preview?.target
            reserve = .setup(screen.reserveStatus(cache, at: now))
            self.elevatedUsageKW = elevatedUsageKW()
            controls = .setup(
                preview: preview, hasTariff: tariff,
                canConfigure: BatteryHoldPresentation.canConfigure(
                    state: state, stateOfCharge: charge?.percent, hasTariff: tariff, at: now))
        }
    }
}
