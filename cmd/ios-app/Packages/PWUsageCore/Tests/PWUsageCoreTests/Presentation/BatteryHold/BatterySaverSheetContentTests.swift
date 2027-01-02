import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

struct BatterySaverSheetContentTests {
    private let now = Date(timeIntervalSinceReferenceDate: 813751200)

    private func content(
        hold: BatteryHold? = nil, charge: Double? = nil, selection: Int = 100,
        tariff: Bool = true, age: TimeInterval = 0, change: (inout BatteryHoldState) -> Void = { _ in }
    ) -> BatterySaverSheetContent? {
        var state = BatteryHoldState()
        state.confirm(.init(hold: hold, notice: nil), asOf: 0, at: now.addingTimeInterval(-age))
        change(&state)
        let screen = BatterySaverScreen(state: state, site: "site-1", selected: "site-1", generation: 1,
                                        authorized: true, reconnect: false)
        return BatterySaverSheetContent(
            screen: screen, charge: BatteryHoldCharge(charge, takenAt: now, now: now),
            selection: selection, cache: SetupReserveCache(), at: now, hasTariff: tariff, elevatedUsageKW: 2.5)
    }

    @Test func setupUsesCurrentChoice() throws {
        let value = try #require(content(charge: 90, selection: 80))
        guard case let .setup(preview, tariff, enabled) = value.controls,
              case .setup(.checking) = value.reserve else { Issue.record("Expected setup"); return }
        #expect(!value.showsActiveBadge)
        #expect(value.target == 80)
        #expect(value.elevatedUsageKW == 2.5)
        #expect(preview?.showsChoice == true)
        #expect(preview?.showsDischargeWarning == true)
        #expect(tariff && enabled)
    }

    @Test func setupNeedsChargeTariffAndCurrentStatus() throws {
        for value in [content(), content(charge: 80, tariff: false), content(charge: 80, age: 86400)] {
            let rows = try #require(value)
            guard case let .setup(preview, _, enabled) = rows.controls else {
                Issue.record("Expected setup")
                return
            }
            #expect(!enabled)
            #expect(preview?.showsDischargeWarning != true)
        }
    }

    @Test(arguments: [true, false])
    func restoreDoesNotDependOnSetup(current: Bool) throws {
        let hold = try BatteryHoldFixture.hold()
        let rows = try #require(content(hold: hold, tariff: false, age: current ? 0 : 86400))
        guard case let .active(active, restore, activity) = rows.controls,
              case let .original(reserve) = rows.reserve else { Issue.record("Expected active hold"); return }
        #expect(active.id == hold.id)
        #expect(restore == current)
        #expect(activity == current)
        #expect(rows.showsActiveBadge == current)
        #expect(rows.elevatedUsageKW == nil)
        #expect(rows.target == hold.targetReserve)
        #expect(reserve == hold.originalReserve)
    }

    @Test func interruptedSetupWaitsAndSubmittingShowsProgress() throws {
        #expect(content { $0.recovery = .refresh } == nil)
        let rows = try #require(content(charge: 50) { $0.pendingCommand = .park(.init()) })
        #expect(rows.progressTitle == "Turning On Battery Saver")
        guard case let .setup(_, _, enabled) = rows.controls else { Issue.record("Expected setup"); return }
        #expect(!enabled)
    }

    @Test func timerOptionsProduceValidCommands() {
        #expect(BatterySaverDuration.quickHours == [2, 4, 6, 8])
        #expect(BatterySaverDuration.timerHours == 1 ... 24)
        for hours in BatterySaverDuration.timerHours {
            #expect(BatterySaverDuration.timer(hours).choice(reserve: 80).isValid)
        }
    }
}
