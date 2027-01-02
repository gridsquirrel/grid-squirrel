import Foundation
import PWUsageCore

enum BatterySaverDuration: Hashable {
    case automatic
    case timer(Int)

    static let quickHours = [2, 4, 6, 8]
    static let timerHours = 1 ... 24

    var title: String {
        switch self {
        case .automatic: "Until job ends"
        case .timer(let hours): hours == 1 ? "1 hour" : "\(hours) hours"
        }
    }

    func choice(reserve: Int?) -> BatteryHoldChoice {
        switch self {
        case .automatic: BatteryHoldChoice(reserveChoice: reserve)
        case .timer(let hours): BatteryHoldChoice(mode: .timer, durationHours: hours, reserveChoice: reserve)
        }
    }
}
