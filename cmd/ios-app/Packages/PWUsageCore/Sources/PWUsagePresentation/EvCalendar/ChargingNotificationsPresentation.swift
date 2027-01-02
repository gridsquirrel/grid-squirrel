/// The words and symbols of the Smart Shift toolbar bell, the one control for EV charging notifications.
struct ChargingNotificationsPresentation {
    enum Action { case requestPermission, openSettings }

    let state: State
    let action: Action
    var accessibilityHint: String { action == .requestPermission ? "" : "Opens notification settings" }

    init?(isCar: Bool, hasCalendars: Bool, permission: ChargeReminderPermission?) {
        guard isCar, hasCalendars, let permission else { return nil }
        state = Self.state(for: permission)
        action = permission == .notDetermined ? .requestPermission : .openSettings
    }

    enum State: Equatable {
        case offer
        case enabled
        case disabled
    }

    static func state(for status: ChargeReminderPermission) -> State {
        if status.allowsDelivery { return .enabled }
        return status == .denied ? .disabled : .offer
    }

    static func symbol(for state: State) -> String {
        switch state {
        case .offer: "bell"
        case .enabled: "bell.fill"
        case .disabled: "bell.slash"
        }
    }

    static func label(for state: State) -> String {
        switch state {
        case .offer: "Notify me when to plug in"
        case .enabled: "Charging notifications on"
        case .disabled: "Charging notifications off"
        }
    }
}
